import test from 'node:test';
import assert from 'node:assert/strict';
import { validatePassword, validateUsername, normalizeUsername, validWorkspace, MAX_CATEGORIES_PER_ACCOUNT, MAX_ITEMS_PER_ACCOUNT, MAX_TAG_LENGTH, MAX_TAGS_PER_ITEM, type UserAccount } from '../../shared/clipnote';
import {
  addClipboardItem,
  toggleFavoriteItem,
  deleteClipboardItem,
  clearAllClipboardItems,
  addTagToItem,
  removeTagFromItem,
  addCategory,
  updateItemCategory,
  renameCategory,
  deleteCategory,
  buildTimelineBuckets,
  filterAndPaginateItems,
} from './clipboardLogic';

test('account names accept email addresses and keep existing usernames valid', () => {
  for (const value of ['keman.wu@outlook.com', 'long.email.address+clipnote@outlook.com', ' studio_user ', '中文账号']) {
    assert.equal(validateUsername(value).valid, true, value);
  }
  assert.equal(validateUsername('a'.repeat(242) + '@example.com').valid, true);
  for (const value of ['', 'ab', 'a'.repeat(25), 'name@', '@example.com', 'a@@example.com', 'a b@example.com', 'a@example..com', 'a'.repeat(243) + '@example.com']) {
    assert.equal(validateUsername(value).valid, false, value);
  }
  assert.equal(normalizeUsername(' Keman.Wu@Outlook.COM '), 'keman.wu@outlook.com');
  assert.match(validateUsername('bad@email').error!, /邮箱/);
  assert.match(validateUsername('bad.name').error!, /仅支持/);
});

test('password validation strictly enforces 12-20 characters', () => {
  assert.equal(validatePassword('short123456').valid, false); // 11 chars
  assert.equal(validatePassword('exact12chars').valid, true); // 12 chars
  assert.equal(validatePassword('twenty_characters_20').valid, true); // 20 chars
  assert.equal(validatePassword('twenty_one_chars_1234').valid, false); // 21 chars
});

function account() {
  return { username: 'test_user', categories: ['未分类', '代码片段'], items: [], createdAt: new Date().toISOString() } as UserAccount;
}

test('clipboard item enforces 5000 char limit and 1000 item account limit', () => {
  const user = account();

  // Empty content rejected
  assert.equal(addClipboardItem(user, { content: '   ' }).ok, false);

  // 5001 chars rejected
  const tooLong = 'a'.repeat(5001);
  assert.equal(addClipboardItem(user, { content: tooLong }).ok, false);

  // 5000 chars accepted
  const exact5000 = 'b'.repeat(5000);
  const ok5000 = addClipboardItem(user, { content: exact5000, category: '代码片段', tags: ['#test', 'long'] });
  assert.ok(ok5000.ok);
  assert.deepEqual(ok5000.item.tags, ['test', 'long']);

  // Fill up to 1000 items
  for (let i = user.items.length; i < MAX_ITEMS_PER_ACCOUNT; i++) {
    user.items.push({
      id: `bulk_${i}`,
      content: `item ${i}`,
      category: '未分类',
      tags: [],
      favorite: false,
      createdAt: new Date().toISOString(),
    });
  }
  assert.equal(user.items.length, 1000);

  // 1001st item must be rejected
  const overQuota = addClipboardItem(user, { content: 'one too many' });
  assert.ok(!overQuota.ok);
  assert.match(overQuota.error, /1000/);
});

test('tags, categories, favorites, delete, and clear all work accurately', () => {
  const user = account();
  const created = addClipboardItem(user, { content: 'hello world', category: '代码片段' });
  assert.ok(created.ok);
  const { item } = created;

  toggleFavoriteItem(user, item.id);
  assert.equal(user.items[0].favorite, true);

  addTagToItem(user, item.id, '#typescript');
  addTagToItem(user, item.id, 'react');
  assert.deepEqual(user.items[0].tags, ['typescript', 'react']);

  removeTagFromItem(user, item.id, 'typescript');
  assert.deepEqual(user.items[0].tags, ['react']);

  assert.equal(addCategory(user, '工作笔记').valid, true);
  assert.equal(renameCategory(user, '代码片段', '核心代码').valid, true);
  assert.equal(user.items[0].category, '核心代码');

  assert.equal(deleteCategory(user, '核心代码'), true);
  assert.equal(user.items[0].category, '未分类');

  assert.equal(deleteClipboardItem(user, item.id), true);
  assert.equal(user.items.length, 0);

  addClipboardItem(user, { content: 'a' });
  addClipboardItem(user, { content: 'b' });
  assert.equal(clearAllClipboardItems(user), 2);
  assert.equal(user.items.length, 0);
});

test('item edits only use saved categories, including legacy names with spaces', () => {
  const user = account();
  user.categories.push(' 旧分类 ');
  const legacy = addClipboardItem(user, { content: 'legacy', category: ' 旧分类 ' });
  const missing = addClipboardItem(user, { content: 'stale selection', category: '已删除' });
  assert.ok(legacy.ok && missing.ok);
  assert.equal(legacy.item.category, ' 旧分类 ');
  assert.equal(missing.item.category, '未分类');
  assert.equal(updateItemCategory(user, missing.item.id, ' 旧分类 '), true);
  assert.equal(updateItemCategory(user, missing.item.id, '已删除'), false);
  assert.equal(missing.item.category, ' 旧分类 ');
  assert.deepEqual(user.categories, ['未分类', '代码片段', ' 旧分类 ']);
  assert.equal(validWorkspace({ ...user, revision: 0 }), true);
});

test('category management and the API agree on capacity and case-insensitive names', () => {
  const user = account();
  for (let index = user.categories.length; index < MAX_CATEGORIES_PER_ACCOUNT; index++) {
    assert.equal(addCategory(user, 'Category ' + index).valid, true);
  }
  const full = { ...user, revision: 0 };
  assert.equal(validWorkspace(full), true);
  assert.equal(validWorkspace({ ...full, categories: [...full.categories, 'Overflow'] }), false);
  assert.match(addCategory(user, 'Overflow').error ?? '', /100/);
  assert.equal(renameCategory(user, 'Category 2', 'category 2').valid, true);
  assert.equal(renameCategory(user, 'Category 3', 'CATEGORY 2').valid, false);
  assert.equal(renameCategory(user, '已删除', 'New').valid, false);
  assert.equal(validWorkspace({ ...user, revision: 1 }), true);
});

test('tag normalization and quota agree across item creation and editing', () => {
  const user = account();
  const stem = 'x'.repeat(MAX_TAG_LENGTH);
  const tags = Array.from({ length: MAX_TAGS_PER_ITEM - 1 }, (_, index) => 'tag_' + index);
  const created = addClipboardItem(user, {
    content: 'Tagged clip', tags: [...tags, stem + 'A', stem.toUpperCase() + 'B'],
  });
  assert.ok(created.ok);
  assert.equal(created.item.tags.length, MAX_TAGS_PER_ITEM);
  assert.equal(created.item.tags.at(-1), stem);
  assert.deepEqual(addTagToItem(user, created.item.id, '#' + stem.toUpperCase()), { valid: true });
  assert.equal(addTagToItem(user, created.item.id, 'Overflow').valid, false);
  assert.equal(removeTagFromItem(user, created.item.id, stem.toUpperCase()), true);
  assert.deepEqual(addTagToItem(user, created.item.id, ' #New '), { valid: true, changed: true });
  assert.equal(created.item.tags.at(-1), 'New');
  assert.equal(validWorkspace({ ...user, revision: 0 }), true);
  assert.equal(addClipboardItem(user, {
    content: 'Too many tags', tags: [...tags, 'overflow', 'another'],
  }).ok, false);
  assert.equal(user.items.length, 1);
});

test('timeline bucketing groups items by date in current month, 上个月, and earlier months (几月)', () => {
  const fixedNow = new Date(2026, 10, 17, 15, 0, 0); // Nov 17, 2026
  const items = Array.from({ length: 18 }, (_, i) => ({ id: String(i), content: 'test', category: '未分类', tags: [], favorite: false, createdAt: new Date(2026, 10 - (i % 4), 17, 12).toISOString() }));
  const buckets = buildTimelineBuckets(items, fixedNow);

  const labels = buckets.map((b) => b.label);
  assert.ok(labels.includes('今天'), 'Should include 今天');
  assert.ok(labels.includes('上个月'), 'Should include 上个月');
  assert.ok(labels.includes('9月'), 'Should include 9月');
  assert.ok(labels.includes('8月'), 'Should include 8月');

  // Check pagination & filtering
  const page1 = filterAndPaginateItems(items, {
    categoryTab: 'ALL',
    timelineKey: 'ALL',
    tagFilter: '',
    searchQuery: '',
    page: 1,
    pageSize: 6,
    now: fixedNow,
  });
  assert.equal(page1.pageItems.length, 6);
  assert.equal(page1.totalPages, 3);
});
