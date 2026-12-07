import assert from 'node:assert/strict';
import { createHash, randomBytes, randomUUID } from 'node:crypto';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { homedir, tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { unstable_dev, unstable_readConfig } from 'wrangler';

const workerConfig = fileURLToPath(new URL('../cloud/wrangler.jsonc', import.meta.url));
const [target, ...extra] = process.argv.slice(2);
if (extra.length || (target?.startsWith('-') && target !== '--local')) {
  console.error('用法：node cliprelay/scripts/verify-cloud.mjs [--local | URL]');
  process.exit(2);
}

async function verifyRelay(base, token) {
  const reader = randomBytes(32).toString('hex');
  const box = createHash('sha256').update(reader).digest('hex');
  const endpoint = new URL('/v1/box/' + box, base).href;
  const object = endpoint + '/' + randomUUID();
  const auth = { Authorization: 'Bearer ' + token };
  const owner = { ...auth, 'X-ClipRelay-Reader': reader };
  const bytes = randomBytes(256);
  const request = (url, method, headers, body) => fetch(url, { method, headers, body, redirect: 'error', signal: AbortSignal.timeout(30000) });
  assert.equal((await request(endpoint, 'GET', {})).status, 401);
  assert.equal((await request(endpoint, 'GET', auth)).status, 403);
  try {
    assert.equal((await request(object, 'PUT', auth, bytes)).status, 204);
    assert.equal((await request(object, 'PUT', auth, bytes)).status, 204);
    assert.equal((await request(object, 'PUT', auth, randomBytes(bytes.length))).status, 409);
    assert.equal((await request(object, 'DELETE', { ...auth, 'X-ClipRelay-Reader': '0'.repeat(64) })).status, 403);
    const response = await request(object, 'GET', owner);
    assert.equal(response.status, 200);
    assert.deepEqual(Buffer.from(await response.arrayBuffer()), bytes);
  } finally {
    assert.equal((await request(object, 'DELETE', owner)).status, 204);
  }
  assert.deepEqual((await (await request(endpoint, 'GET', owner)).json()).ids, []);
  const gw = await request(new URL('/v1/gateway', base).href, 'GET', auth);
  assert.equal(gw.status, 200);
  const gwJson = await gw.json();
  assert.equal(gwJson.mode, 'hub-gateway');
  assert.equal(gwJson.forwarding, true);
  const storeObj = new URL('/v1/store/' + box + '/' + randomUUID(), base).href;
  assert.equal((await request(storeObj, 'PUT', auth, bytes)).status, 204);
  assert.equal((await request(storeObj, 'GET', owner)).status, 200);
  assert.equal((await request(storeObj, 'DELETE', owner)).status, 204);
  console.log('PASS Worker authentication, reader isolation, immutable retry, conflict, cleanup, gateway storage');
}

async function verifyLocal() {
  const scratch = await mkdtemp(join(tmpdir(), 'cliprelay-verify-cloud-'));
  const token = randomBytes(32).toString('hex');
  let worker;
  try {
    worker = await unstable_dev(fileURLToPath(new URL('../cloud/relay.js', import.meta.url)), {
      config: workerConfig,
      ip: '127.0.0.1',
      port: 0,
      local: true,
      persistTo: scratch,
      vars: { RELAY_TOKEN: token },
      logLevel: 'error',
      experimental: { disableExperimentalWarning: true, disableDevRegistry: true },
    });
    await verifyRelay(new URL('http://127.0.0.1:' + worker.port), token);
  } finally {
    try {
      await worker?.stop();
    } finally {
      await rm(scratch, { recursive: true, force: true });
    }
  }
}

if (target === '--local') {
  await verifyLocal();
} else {
  const config = process.env.CLIPRELAY_CONFIG_DIR ?? join(homedir(), '.config', 'cliprelay-test');
  const { RELAY_TOKEN } = JSON.parse(await readFile(join(config, 'worker-secrets.json'), 'utf8'));
  assert.match(RELAY_TOKEN, /^[a-f0-9]{64}$/);
  const { routes } = unstable_readConfig({ config: workerConfig });
  await verifyRelay(new URL(target ?? 'https://' + routes.find(route => route.custom_domain).pattern), RELAY_TOKEN);
}
