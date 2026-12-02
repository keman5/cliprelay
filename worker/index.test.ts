import test from 'node:test';
import assert from 'node:assert/strict';
import { validWorkspace } from '../shared/clipnote';
import worker from './index';
import { hashPassword } from './session';

test('password hashing is salted, deterministic and never plaintext', async () => {
  const hash = await hashPassword('ValidPassword123', 'one');
  assert.equal(hash.length, 64);
  assert.equal(hash, await hashPassword('ValidPassword123', 'one'));
  assert.notEqual(hash, await hashPassword('ValidPassword123', 'two'));
});
test('workspace validation rejects malformed and oversized data', () => {
  const data = { revision: 0, categories: ['未分类'], items: [{ id: 'one', content: 'hello', category: '未分类', tags: [], favorite: false, createdAt: new Date().toISOString() }] };
  assert.equal(validWorkspace(data), true);
  assert.equal(validWorkspace({ ...data, revision: -1 }), false);
  assert.equal(validWorkspace({ ...data, categories: ['未分类', '未分类'] }), false);
  assert.equal(validWorkspace({ ...data, categories: ['未分类', 'ALL'] }), false);
  assert.equal(validWorkspace({ ...data, categories: ['未分类', '   '] }), false);
  assert.equal(validWorkspace({ ...data, categories: ['未分类', 'a'.repeat(17)] }), false);
  assert.equal(validWorkspace({ ...data, categories: ['未分类', ' 旧分类 '] }), true);
  assert.equal(validWorkspace({ ...data, items: [null] }), false);
  assert.equal(validWorkspace({ ...data, items: [...data.items, ...data.items] }), false);
  assert.equal(validWorkspace({ ...data, items: [{ ...data.items[0], content: 'x'.repeat(5001) }] }), false);
  assert.equal(validWorkspace({ ...data, items: [{ ...data.items[0], category: 'other' }] }), false);
  assert.equal(validWorkspace({ ...data, items: [{ ...data.items[0], favorite: 'false' }] }), false);
});
test('cross-origin writes fail before reaching the database', async () => {
  const response = await worker.fetch(new Request('https://clipnote.macseek.cc/api/register', { method: 'POST', headers: { Origin: 'https://other.example', 'Content-Type': 'application/json' }, body: '{}' }), {} as any);
  assert.equal(response.status, 403);
});

test('invalid request JSON and dependency failures return distinct responses', async (context) => {
  const log = context.mock.method(console, 'error', () => {});
  const env = {
    AUTH_LIMITER: { limit: async () => ({ success: true }) },
    DB: { prepare() { throw new SyntaxError('private database information'); } },
  } as unknown as Parameters<typeof worker.fetch>[1];
  const malformed = await worker.fetch(new Request('https://clipnote.macseek.cc/api/login', {
    method: 'POST',
    headers: { Origin: 'https://clipnote.macseek.cc', 'Content-Type': 'application/json' },
    body: '{',
  }), env);
  assert.equal(malformed.status, 400);
  assert.deepEqual(await malformed.json(), { error: '请求 JSON 无效' });
  const workspaceRequest = new Request('https://clipnote.macseek.cc/api/workspace', {
    method: 'PUT',
    headers: { Origin: 'https://clipnote.macseek.cc', 'Content-Type': 'application/json' },
    body: '{',
  });
  const authenticated = {
    DB: { prepare: () => ({ bind: () => ({ first: async () => ({ id: 'test', remember: 0 }) }) }) },
  } as unknown as Parameters<typeof worker.fetch>[1];
  const malformedWorkspace = await worker.fetch(workspaceRequest, authenticated);
  assert.equal(malformedWorkspace.status, 400);
  assert.deepEqual(await malformedWorkspace.json(), { error: '请求 JSON 无效' });
  assert.equal(log.mock.callCount(), 0);

  const outage = await worker.fetch(new Request('https://clipnote.macseek.cc/api/session'), env);
  assert.equal(outage.status, 503);
  assert.equal(outage.headers.get('Cache-Control'), 'no-store');
  assert.deepEqual(await outage.json(), { error: '服务暂时不可用，请稍后重试' });
  assert.deepEqual(log.mock.calls.map(call => call.arguments), [['ClipNote API error', { status: 503 }]]);
});
