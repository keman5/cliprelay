import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
const base = process.argv[2] || 'http://localhost:8787';
const isLocal = ['localhost', '127.0.0.1', '[::1]'].includes(new URL(base).hostname);
const suffix = randomBytes(5).toString('hex');
const names = [`verify.a.${suffix}@example.com`, `verify_b_${suffix}`];
const password = randomBytes(9).toString('hex');
const call = async (path, method = 'GET', body, cookie = '') => {
  const response = await fetch(base + '/api' + path, { method, headers: { Origin: new URL(base).origin, 'Content-Type': 'application/json', Cookie: cookie }, body: body === undefined ? undefined : JSON.stringify(body) });
  return { status: response.status, data: await response.json(), cookie: response.headers.get('set-cookie')?.split(';')[0], headers: response.headers };
};
assert.equal((await call('/session')).data, null);
assert.equal((await call('/workspace', 'PUT', {})).status, 401);
let a = await call('/register', 'POST', { username: names[0], password, remember: true });
assert.equal(a.status, 200);
assert.equal(a.data.account.items.length, 0);
assert.equal('password' in a.data.account, false);
assert.match(a.headers.get('set-cookie'), /HttpOnly; Secure; SameSite=Lax; Max-Age=2592000/);
const cookieA = a.cookie;
assert.equal((await call('/register', 'POST', { username: names[0].toUpperCase(), password, remember: false })).status, 409);
const item = { id: 'verify_item', content: 'private note 中文', category: '未分类', tags: ['test'], favorite: true, createdAt: new Date().toISOString() };
const state = { ...a.data.account, revision: 0, items: [item] };
assert.equal((await call('/workspace', 'PUT', state, cookieA)).status, 200);
assert.equal((await call('/workspace', 'PUT', { ...state, items: [] }, cookieA)).status, 409);
a = await call('/session', 'GET', undefined, cookieA);
assert.deepEqual(a.data.account.items, [item]);
const b = await call('/register', 'POST', { username: names[1], password, remember: false });
assert.equal(b.status, 200);
assert.doesNotMatch(b.headers.get('set-cookie'), /Max-Age/);
assert.equal(b.data.account.items.length, 0);
assert.equal((await call('/workspace', 'PUT', { ...state, username: names[0] }, b.cookie)).status, 200);
assert.deepEqual((await call('/session', 'GET', undefined, cookieA)).data.account.items, [item]);
assert.equal((await call('/workspace', 'PUT', { ...state, revision: 1, items: [{ ...item, content: 'x'.repeat(5001) }] }, cookieA)).status, 400);
if (isLocal) {
  const bulk = Array.from({ length: 1000 }, (_, i) => ({ ...item, id: `bulk_${i}`, content: '测'.repeat(5000) }));
  assert.equal((await call('/workspace', 'PUT', { ...state, revision: 1, items: bulk }, cookieA)).status, 200);
  assert.equal((await call('/session', 'GET', undefined, cookieA)).data.account.items.length, 1000);
  assert.equal((await call('/workspace', 'PUT', { ...state, revision: 2, items: [] }, cookieA)).status, 200);
  const candidates = ['left', 'right'].map(id => ({ ...item, id }));
  const results = await Promise.all(candidates.map(candidate =>
    call('/workspace', 'PUT', { ...state, revision: 3, items: [candidate] }, cookieA)));
  assert.deepEqual(results.map(result => result.status).sort(), [200, 409]);
  const winner = candidates[results.findIndex(result => result.status === 200)];
  const afterConcurrentWrites = (await call('/session', 'GET', undefined, cookieA)).data;
  assert.equal(afterConcurrentWrites.revision, 4);
  assert.deepEqual(afterConcurrentWrites.account.items, [winner]);
  const snapshot = (revision) => {
    const category = 'revision_' + revision;
    return { revision, categories: ['未分类', category], items: [{ ...item, id: category, category }] };
  };
  for (let revision = 4; revision < 12; revision++) {
    const [save, ...reads] = await Promise.all([
      call('/workspace', 'PUT', { ...snapshot(revision + 1), revision }, cookieA),
      ...Array.from({ length: 6 }, () => call('/session', 'GET', undefined, cookieA)),
    ]);
    assert.equal(save.status, 200);
    for (const { status, data } of reads) {
      assert.equal(status, 200);
      assert.ok(data.revision === revision || data.revision === revision + 1);
      const expected = snapshot(data.revision);
      if (expected.revision === 4) {
        assert.deepEqual(data.account.items, [winner]);
      } else {
        assert.deepEqual(data.account.items, expected.items);
        assert.deepEqual(data.account.categories, expected.categories);
      }
    }
  }
  const fullCategories = ['未分类', ' 旧分类 ', ...Array.from({ length: 98 }, (_, i) => 'category_' + i)];
  const fullWorkspace = { revision: 12, categories: fullCategories, items: [{ ...item, category: ' 旧分类 ' }] };
  assert.equal((await call('/workspace', 'PUT', fullWorkspace, cookieA)).status, 200);
  assert.equal((await call('/workspace', 'PUT', {
    ...fullWorkspace, revision: 13, categories: [...fullCategories, 'overflow'],
  }, cookieA)).status, 400);
  const { data: savedCategories } = await call('/session', 'GET', undefined, cookieA);
  assert.equal(savedCategories.revision, 13);
  assert.deepEqual(savedCategories.account.categories, fullCategories);
  assert.deepEqual(savedCategories.account.items, fullWorkspace.items);
}
assert.equal((await call('/logout', 'POST', undefined, cookieA)).status, 200);
assert.equal((await call('/session', 'GET', undefined, cookieA)).data, null);
const login = await call('/login', 'POST', { username: names[0], password, remember: false });
assert.equal(login.status, 200);
for (let i = 0; i < 3; i++) {
  const failure = await call('/login', 'POST', { username: names[1], password: 'WrongPassword123', remember: false });
  assert.equal(failure.status, i < 2 ? 401 : 429);
  if (i === 2) {
    assert.ok(failure.data.retryAt - Date.now() > 14390000);
    assert.ok(Number(failure.headers.get('Retry-After')) <= 14400);
  }
}
assert.deepEqual((await call('/session', 'GET', undefined, b.cookie)).data.account.items, [item]);
assert.equal((await call('/login', 'POST', { username: names[1], password, remember: false })).status, 429);
await call('/logout', 'POST', undefined, login.cookie);
await call('/logout', 'POST', undefined, b.cookie);
console.log('PASS: registration, duplicate prevention, hashing boundary, session, persistence, isolation, conflict, validation, logout, login, temporary lockout' + (isLocal ? ', 1000 × 5000 Unicode characters concurrent snapshots and category capacity' : ''));
console.log('Test users (cleanup via D1): ' + names.join(', '));
