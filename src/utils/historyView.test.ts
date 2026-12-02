import test from 'node:test';
import assert from 'node:assert/strict';
import { initialHistoryView, reduceHistoryView } from './historyView';

test('changing filters restarts pagination, while renaming the selected category preserves it', () => {
  const view = { ...initialHistoryView, categoryTab: '代码', timelineKey: 'today', page: 3 };
  const filtered = reduceHistoryView(view, { type: 'filter', filters: { tagFilter: 'typescript' } });
  assert.deepEqual(filtered, { ...view, tagFilter: 'typescript', page: 1 });
  assert.deepEqual(reduceHistoryView(view, { type: 'replaceCategory', previous: '代码', category: '开发' }), {
    ...view,
    categoryTab: '开发',
  });
});

test('reset clears search, while signing in retains the search and page size', () => {
  const view = { ...initialHistoryView, categoryTab: '代码', tagFilter: 'typescript', searchQuery: 'test', page: 4, pageSize: 5 };
  assert.deepEqual(reduceHistoryView(view, { type: 'reset' }), { ...initialHistoryView, pageSize: 5 });
  assert.deepEqual(reduceHistoryView(view, { type: 'authenticate' }), {
    ...initialHistoryView,
    searchQuery: 'test',
    pageSize: 5,
  });
});

test('clear confirmation stays tied to the selected category and ends when it changes', () => {
  const view = { ...initialHistoryView, categoryTab: '代码' };
  const pending = reduceHistoryView(view, { type: 'requestClear' });
  assert.equal(pending.clearScope, '代码');
  assert.equal(reduceHistoryView(pending, { type: 'filter', filters: { searchQuery: 'test' } }).clearScope, '代码');
  assert.equal(reduceHistoryView(pending, { type: 'filter', filters: { categoryTab: 'ALL' } }).clearScope, null);
  assert.equal(reduceHistoryView(pending, { type: 'replaceCategory', previous: '代码', category: '开发' }).clearScope, null);
  assert.equal(reduceHistoryView(pending, { type: 'authenticate' }).clearScope, null);
});
