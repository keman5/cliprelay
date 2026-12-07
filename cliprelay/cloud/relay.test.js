import assert from 'node:assert/strict';
import test from 'node:test';
import relay from './relay.js';

test('mailbox failures use a stable response and restricted logs', async (context) => {
  const log = context.mock.method(console, 'error', () => {});
  const token = 'fixture-token';
  const request = () => new Request('https://relay.example/v1/box/' + 'a'.repeat(64) +
    '/00000000-0000-4000-8000-000000000000', {
    method: 'PUT',
    headers: { Authorization: 'Bearer ' + token, 'Content-Length': '1' },
    body: 'x',
  });
  const unavailable = () => { throw new Error('private dependency details'); };
  const mailbox = { put: unavailable };
  const limited = await relay.fetch(request(), {
    RELAY_TOKEN: token, LIMIT: { limit: () => ({ success: false }) }, BOX: mailbox,
  });
  assert.equal(limited.status, 429);
  assert.equal(log.mock.callCount(), 0);

  for (const limit of [unavailable, () => ({ success: true })]) {
    const result = await relay.fetch(request(), {
      RELAY_TOKEN: token, LIMIT: { limit }, BOX: mailbox,
    });
    assert.equal(result.status, 500);
    assert.equal(result.headers.get('Cache-Control'), 'no-store');
    assert.equal(await result.text(), '');
  }
  assert.deepEqual(log.mock.calls.map(call => call.arguments), [
    ['ClipRelay request failed', { phase: 'rate limit', status: 500 }],
    ['ClipRelay request failed', { phase: 'mailbox', status: 500 }],
  ]);
});

test('multi-hub tokens isolate namespaces and expose gateway status', async () => {
  const store = new Map();
  const bucket = {
    async put(key, body, opts) {
      if (opts?.onlyIf?.etagDoesNotMatch === '*' && store.has(key)) return null;
      store.set(key, new Uint8Array(body));
      return { key };
    },
    async get(key) {
      const data = store.get(key);
      if (!data) return null;
      return { size: data.byteLength, body: data, arrayBuffer: async () => data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength) };
    },
    async list({ prefix }) {
      const objects = [...store.keys()].filter(k => k.startsWith(prefix)).map(key => ({ key }));
      return { objects, truncated: false, cursor: null };
    },
    async delete(key) { store.delete(key); },
  };
  const env = {
    RELAY_TOKEN: 'master-token',
    HUB_TOKENS: JSON.stringify(['hub-alpha', 'hub-beta']),
    RETENTION_DAYS: '30',
    LIMIT: { limit: () => ({ success: true }) },
    BOX: bucket,
  };
  const reader = 'b'.repeat(64);
  const boxBytes = new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(reader)));
  const box = Array.from(boxBytes, b => b.toString(16).padStart(2, '0')).join('');
  const id = '11111111-1111-4111-8111-111111111111';

  const info = await relay.fetch(new Request('https://relay.example/v1/gateway', {
    headers: { Authorization: 'Bearer hub-alpha' },
  }), env);
  assert.equal(info.status, 200);
  assert.deepEqual(await info.json(), {
    version: 1, mode: 'hub-gateway', storage: 'r2', retentionDays: 30, forwarding: true, maxWireBytes: 10_080_000,
  });

  const putAlpha = await relay.fetch(new Request(`https://relay.example/v1/store/${box}/${id}`, {
    method: 'PUT',
    headers: { Authorization: 'Bearer hub-alpha', 'Content-Length': '3' },
    body: 'abc',
  }), env);
  assert.equal(putAlpha.status, 204);

  const listBeta = await relay.fetch(new Request(`https://relay.example/v1/store/${box}`, {
    headers: { Authorization: 'Bearer hub-beta', 'X-ClipRelay-Reader': reader },
  }), env);
  assert.equal(listBeta.status, 200);
  assert.deepEqual(await listBeta.json(), { ids: [], cursor: null });

  const listAlpha = await relay.fetch(new Request(`https://relay.example/v1/store/${box}`, {
    headers: { Authorization: 'Bearer hub-alpha', 'X-ClipRelay-Reader': reader },
  }), env);
  assert.equal(listAlpha.status, 200);
  assert.deepEqual(await listAlpha.json(), { ids: [id], cursor: null });

  const unauthorized = await relay.fetch(new Request('https://relay.example/v1/gateway', {
    headers: { Authorization: 'Bearer wrong-token' },
  }), env);
  assert.equal(unauthorized.status, 401);
});
