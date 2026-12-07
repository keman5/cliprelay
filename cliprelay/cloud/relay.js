const maxWire = 10_080_000;
const defaultRetentionDays = 30;
const reply = (status, body = null) => new Response(body, {status, headers: {"Cache-Control":"no-store"}});
const jsonReply = (data, status = 200) => Response.json(data, {status, headers: {"Cache-Control":"no-store"}});

async function digest(value) {
  const bytes = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value)));
  return Array.from(bytes, b => b.toString(16).padStart(2, "0")).join("");
}

function parseHubTokens(raw) {
  if (!raw || typeof raw !== "string") return [];
  const trimmed = raw.trim();
  if (!trimmed) return [];
  if (trimmed.startsWith("[")) {
    try {
      const parsed = JSON.parse(trimmed);
      return Array.isArray(parsed) ? parsed.filter(v => typeof v === "string" && v.length > 0) : [];
    } catch { return []; }
  }
  return trimmed.split(",").map(s => s.trim()).filter(Boolean);
}

async function authenticateHub(request, env) {
  const header = request.headers.get("Authorization") || "";
  if (!header.startsWith("Bearer ")) return null;
  const token = header.slice(7);
  if (!token) return null;
  const tokenDigest = await digest(token);
  if (env.RELAY_TOKEN && tokenDigest === await digest(env.RELAY_TOKEN)) {
    return { namespace: "" };
  }
  for (const candidate of parseHubTokens(env.HUB_TOKENS)) {
    if (tokenDigest === await digest(candidate)) {
      return { namespace: "hub/" + await digest("hub:" + candidate) + "/" };
    }
  }
  return null;
}

async function readBody(request, length) {
  if (!request.body) return null;
  const reader = request.body.getReader();
  const bytes = new Uint8Array(length);
  let offset = 0;
  try {
    for (;;) {
      const {done, value} = await reader.read();
      if (done) return offset === length ? bytes : null;
      if (value.length > length - offset) {
        await reader.cancel();
        return null;
      }
      bytes.set(value, offset);
      offset += value.length;
    }
  } finally { reader.releaseLock(); }
}

async function mailbox(request, url, storage, prefix, box, id) {
  if (request.method === "PUT" && id) {
    const length = Number(request.headers.get("Content-Length"));
    if (!Number.isSafeInteger(length) || length < 1 || length > maxWire) return reply(413);
    // An immutable event can be safely retried after a lost acknowledgement.
    const body = await readBody(request, length);
    if (!body) return reply(400);
    const added = await storage.put(prefix + id, body, {onlyIf:{etagDoesNotMatch:"*"}});
    if (!added) {
      const previous = await storage.get(prefix + id);
      if (!previous || previous.size !== length) return reply(409);
      const a = new Uint8Array(await previous.arrayBuffer()), b = new Uint8Array(body);
      if (!a.every((v,i) => b[i] === v)) return reply(409);
    }
    return reply(204);
  }
  const reader = request.headers.get("X-ClipRelay-Reader") || "";
  if (!/^[a-f0-9]{64}$/.test(reader) || await digest(reader) !== box) return reply(403);
  if (!id && request.method === "GET") {
    const cursor = url.searchParams.get("cursor") || undefined;
    const result = await storage.list({prefix, limit:30, cursor});
    return jsonReply({ids:result.objects.map(o=>o.key.slice(prefix.length)),cursor:result.truncated?result.cursor:null});
  }
  if (id && request.method === "GET") {
    const object = await storage.get(prefix + id);
    return object ? reply(200,object.body) : reply(404);
  }
  if (id && request.method === "DELETE") { await storage.delete(prefix + id); return reply(204); }
  return reply(405);
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname === "/health" && request.method === "GET") return reply(200, "ClipRelay/1");
    const auth = await authenticateHub(request, env);
    if (!auth) return reply(401);

    const isGatewayInfo = url.pathname === "/v1/gateway" && request.method === "GET";
    const route = /^\/v1\/(box|store)\/([a-f0-9]{64})(?:\/([a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}))?$/.exec(url.pathname);
    if (!isGatewayInfo && !route) return reply(404);

    let phase = "rate limit";
    try {
      const limit = await env.LIMIT.limit({key: request.headers.get("CF-Connecting-IP") || "local"});
      if (!limit.success) return reply(429);
      if (isGatewayInfo) {
        const retentionDays = Number.isSafeInteger(Number(env.RETENTION_DAYS)) && Number(env.RETENTION_DAYS) > 0
          ? Number(env.RETENTION_DAYS)
          : defaultRetentionDays;
        return jsonReply({
          version: 1,
          mode: "hub-gateway",
          storage: "r2",
          retentionDays,
          forwarding: true,
          maxWireBytes: maxWire
        });
      }
      phase = "mailbox";
      const [, kind, box, id] = route;
      const root = kind === "store" ? "store/" : "v1/";
      const prefix = root + auth.namespace + box + "/";
      return await mailbox(request, url, env.BOX, prefix, box, id);
    } catch {
      console.error("ClipRelay request failed", {phase, status: 500});
      return reply(500);
    }
  }
};
