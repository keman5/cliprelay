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
