import {
  DEFAULT_CATEGORY, MAX_CATEGORY_LENGTH, MAX_CATEGORIES_PER_ACCOUNT, MAX_CONTENT_LENGTH, MAX_ITEMS_PER_ACCOUNT, MAX_TAG_LENGTH, MAX_TAGS_PER_ITEM,
  categoryNameIssue, categoryNameKey, type ClipboardItem, type UserAccount, type ValidationResult,
} from '../../shared/clipnote';

export interface AddItemInput {
  content: string;
  category?: string;
  tags?: string[];
  now?: Date;
}

export type AddItemResult =
  | { ok: true; item: ClipboardItem; account: UserAccount }
  | { ok: false; error: string };

export interface TimelineBucket {
  key: string;
  label: string;       // e.g., "今天", "11月14日", "上个月", "9月", "8月"
  subLabel: string;    // e.g., "11月17日", "周六", "10月", "2026年"
  kind: 'date' | 'last-month' | 'month';
  count: number;
  latestTimestamp: number;
}

export interface FilterOptions {
  categoryTab: string; // 'ALL' | 'FAVORITES' | category name
  timelineKey: string; // 'ALL' | bucket.key
  tagFilter: string;   // '' | tag name
  searchQuery: string;
  page: number;
  pageSize: number;
  now?: Date;
}

export interface PaginatedResult {
  filteredItems: ClipboardItem[];
  pageItems: ClipboardItem[];
  totalFiltered: number;
  totalPages: number;
  currentPage: number;
}

export function tagNameKey(tag: string): string {
  return tag.toLowerCase();
}

function normalizeTag(tag: string): string {
  return tag.trim().replace(/^#+/, '').trim().slice(0, MAX_TAG_LENGTH).trimEnd();
}

function normalizeTags(tags: string[]): string[] {
  const unique = new Map<string, string>();
  for (const raw of tags) {
    const tag = normalizeTag(raw);
    const key = tagNameKey(tag);
    if (tag && !unique.has(key)) unique.set(key, tag);
  }
  return [...unique.values()];
}

const tagLimitMessage = `每条记录最多保存 ${MAX_TAGS_PER_ITEM} 个标签`;

export function existingCategory(categories: readonly string[], selected?: string): string {
  return selected !== undefined && categories.includes(selected) ? selected : DEFAULT_CATEGORY;
}

export function addClipboardItem(
  account: UserAccount,
  input: AddItemInput
): AddItemResult {
  const rawContent = input.content ?? '';
  if (!rawContent.trim()) {
    return { ok: false, error: '剪切板内容不能为空' };
  }
  if (rawContent.length > MAX_CONTENT_LENGTH) {
    return {
      ok: false,
      error: `单条内容最长支持 ${MAX_CONTENT_LENGTH} 个字符（当前 ${rawContent.length} 个字符）`,
    };
  }
  if (account.items.length >= MAX_ITEMS_PER_ACCOUNT) {
    return {
      ok: false,
      error: `每个账号最多保存 ${MAX_ITEMS_PER_ACCOUNT} 条记录，请先删除部分旧记录或清空`,
    };
  }

  const tags = normalizeTags(input.tags ?? []);
  if (tags.length > MAX_TAGS_PER_ITEM) return { ok: false, error: tagLimitMessage };

  const now = input.now ?? new Date();
  const newItem: ClipboardItem = {
    id: `clip_${now.getTime()}_${Math.random().toString(36).slice(2, 8)}`,
    content: rawContent,
    category: existingCategory(account.categories, input.category),
    tags,
    favorite: false,
    createdAt: now.toISOString(),
  };

  account.items = [newItem, ...account.items];
  return { ok: true, item: newItem, account };
}

export function toggleFavoriteItem(account: UserAccount, itemId: string): boolean {
  const target = account.items.find((it) => it.id === itemId);
  if (!target) return false;
  target.favorite = !target.favorite;
  return true;
}

export function deleteClipboardItem(account: UserAccount, itemId: string): boolean {
  const before = account.items.length;
  account.items = account.items.filter((it) => it.id !== itemId);
  return account.items.length < before;
}

function matchesCategoryScope(item: ClipboardItem, category?: string): boolean {
  if (!category || category === 'ALL') return true;
  if (category === 'FAVORITES') return item.favorite;
  return item.category === category;
}

export function clearAllClipboardItems(account: UserAccount, categoryFilter?: string): number {
  const before = account.items.length;
  account.items = account.items.filter((item) => !matchesCategoryScope(item, categoryFilter));
  return before - account.items.length;
}

export function addTagToItem(account: UserAccount, itemId: string, newTag: string): ValidationResult & { changed?: true } {
  const item = account.items.find((it) => it.id === itemId);
  if (!item) return { valid: false, error: '该条目不存在' };
  const tag = normalizeTag(newTag);
  if (!tag) return { valid: false, error: '标签名称不能为空' };
  const key = tagNameKey(tag);
  if (item.tags.some((existing) => tagNameKey(existing) === key)) return { valid: true };
  if (item.tags.length >= MAX_TAGS_PER_ITEM) return { valid: false, error: tagLimitMessage };
  item.tags = [...item.tags, tag];
  return { valid: true, changed: true };
}

export function removeTagFromItem(account: UserAccount, itemId: string, tagToRemove: string): boolean {
  const item = account.items.find((it) => it.id === itemId);
  if (!item) return false;
  const key = tagNameKey(tagToRemove);
  const tags = item.tags.filter((tag) => tagNameKey(tag) !== key);
  if (tags.length === item.tags.length) return false;
  item.tags = tags;
  return true;
}

export function updateItemCategory(account: UserAccount, itemId: string, newCategory: string): boolean {
  const item = account.items.find((it) => it.id === itemId);
  if (!item || item.category === newCategory || !account.categories.includes(newCategory)) return false;
  item.category = newCategory;
  return true;
}

function categoryNameError(name: string, previous?: string): string | undefined {
  switch (categoryNameIssue(name)) {
    case 'empty': return previous === undefined ? '分类名称不能为空' : '新分类名称不能为空';
    case 'length': return `分类名称最多 ${MAX_CATEGORY_LENGTH} 个字符`;
    case 'reserved': return '该分类名称为系统保留名称';
    case null: return undefined;
  }
}

export function addCategory(account: UserAccount, categoryName: string): ValidationResult {
  const trimmed = categoryName.trim();
  const error = categoryNameError(trimmed);
  if (error) return { valid: false, error };
  if (account.categories.some((name) => categoryNameKey(name) === categoryNameKey(trimmed))) {
    return { valid: false, error: '该分类已存在' };
  }
  if (account.categories.length >= MAX_CATEGORIES_PER_ACCOUNT) {
    return { valid: false, error: `每个账号最多保存 ${MAX_CATEGORIES_PER_ACCOUNT} 个分类` };
  }
  account.categories.push(trimmed);
  return { valid: true };
}

export function renameCategory(account: UserAccount, oldName: string, newName: string): ValidationResult {
  if (oldName === DEFAULT_CATEGORY) {
    return { valid: false, error: '默认“未分类”不可重命名' };
  }
  if (!account.categories.includes(oldName)) return { valid: false, error: '该分类不存在' };
  const trimmed = newName.trim();
  const error = categoryNameError(trimmed, oldName);
  if (error) return { valid: false, error };
  if (account.categories.some((c) => c !== oldName && categoryNameKey(c) === categoryNameKey(trimmed))) {
    return { valid: false, error: '同名分类已存在' };
  }
  account.categories = account.categories.map((c) => (c === oldName ? trimmed : c));
  account.items.forEach((it) => {
    if (it.category === oldName) {
      it.category = trimmed;
    }
  });
  return { valid: true };
}

export function deleteCategory(account: UserAccount, categoryName: string): boolean {
  if (categoryName === DEFAULT_CATEGORY) return false;
  const exists = account.categories.includes(categoryName);
  if (!exists) return false;
  account.categories = account.categories.filter((c) => c !== categoryName);
  if (!account.categories.includes(DEFAULT_CATEGORY)) {
    account.categories.unshift(DEFAULT_CATEGORY);
  }
  account.items.forEach((it) => {
    if (it.category === categoryName) {
      it.category = DEFAULT_CATEGORY;
    }
  });
  return true;
}

/**
 * Computes the timeline bucket descriptor for a given item timestamp relative to `now`.
 * - Entries in the current calendar month are grouped by specific date ("今天", "昨天", "11月14日", etc.).
 * - Entries in the immediately preceding calendar month are grouped under "上个月" (with subLabel e.g. "10月").
 * - Entries from earlier months are grouped by month ("9月", "8月", or "2025年12月").
 */
export function getItemTimelineBucket(isoDate: string, now: Date = new Date()): Omit<TimelineBucket, 'count' | 'latestTimestamp'> {
  const d = new Date(isoDate);
  const nowYear = now.getFullYear();
  const nowMonth = now.getMonth(); // 0-indexed
  const nowDay = now.getDate();

  const itemYear = d.getFullYear();
  const itemMonth = d.getMonth();
  const itemDay = d.getDate();

  const mm = String(itemMonth + 1).padStart(2, '0');
  const dd = String(itemDay).padStart(2, '0');

  // Same year and same month -> group by specific Date (按日期)
  if (itemYear === nowYear && itemMonth === nowMonth) {
    const key = `date-${itemYear}-${mm}-${dd}`;
    if (itemDay === nowDay) {
      return {
        key,
        label: '今天',
        subLabel: `${itemMonth + 1}月${itemDay}日`,
        kind: 'date',
      };
    }
    const yesterday = new Date(nowYear, nowMonth, nowDay - 1);
    if (
      yesterday.getFullYear() === itemYear &&
      yesterday.getMonth() === itemMonth &&
      yesterday.getDate() === itemDay
    ) {
      return {
        key,
        label: '昨天',
        subLabel: `${itemMonth + 1}月${itemDay}日`,
        kind: 'date',
      };
    }
    const weekdays = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'];
    return {
      key,
      label: `${itemMonth + 1}月${itemDay}日`,
      subLabel: weekdays[d.getDay()],
      kind: 'date',
    };
  }

  // Check if it is the immediately preceding month (上个月)
  const prevMonthDate = new Date(nowYear, nowMonth - 1, 1);
  if (itemYear === prevMonthDate.getFullYear() && itemMonth === prevMonthDate.getMonth()) {
    return {
      key: `last-month-${itemYear}-${mm}`,
      label: '上个月',
      subLabel: `${itemMonth + 1}月`,
      kind: 'last-month',
    };
  }

  // Otherwise group by Month (几月)
  const sameYear = itemYear === nowYear;
  return {
    key: `month-${itemYear}-${mm}`,
    label: sameYear ? `${itemMonth + 1}月` : `${itemYear}年${itemMonth + 1}月`,
    subLabel: `${itemYear}年`,
    kind: 'month',
  };
}

export function buildTimelineBuckets(items: ClipboardItem[], now: Date = new Date()): TimelineBucket[] {
  const map = new Map<string, TimelineBucket>();

  for (const item of items) {
    const ts = new Date(item.createdAt).getTime();
    const desc = getItemTimelineBucket(item.createdAt, now);
    const existing = map.get(desc.key);
    if (existing) {
      existing.count += 1;
      if (ts > existing.latestTimestamp) {
        existing.latestTimestamp = ts;
      }
    } else {
      map.set(desc.key, {
        ...desc,
        count: 1,
        latestTimestamp: ts,
      });
    }
  }

  return Array.from(map.values()).sort((a, b) => b.latestTimestamp - a.latestTimestamp);
}

export function filterAndPaginateItems(
  items: ClipboardItem[],
  options: FilterOptions
): PaginatedResult {
  const now = options.now ?? new Date();
  const query = options.searchQuery.trim().toLowerCase();
  const tagQuery = tagNameKey(options.tagFilter.trim());

  const filteredItems = items.filter((item) => {
    if (!matchesCategoryScope(item, options.categoryTab)) return false;

    // Timeline filter
    if (options.timelineKey && options.timelineKey !== 'ALL') {
      const bucket = getItemTimelineBucket(item.createdAt, now);
      if (bucket.key !== options.timelineKey) return false;
    }

    // Tag filter
    if (tagQuery) {
      const hasTag = item.tags.some((tag) => tagNameKey(tag) === tagQuery);
      if (!hasTag) return false;
    }

    // Search query
    if (query) {
      const inContent = item.content.toLowerCase().includes(query);
      const inCategory = item.category.toLowerCase().includes(query);
      const inTags = item.tags.some((t) => t.toLowerCase().includes(query));
      if (!inContent && !inCategory && !inTags) return false;
    }

    return true;
  });

  const totalFiltered = filteredItems.length;
  const pageSize = Math.max(1, options.pageSize || 10);
  const totalPages = Math.max(1, Math.ceil(totalFiltered / pageSize));
  const currentPage = Math.min(Math.max(1, options.page || 1), totalPages);
  const startIndex = (currentPage - 1) * pageSize;
  const pageItems = filteredItems.slice(startIndex, startIndex + pageSize);

  return {
    filteredItems,
    pageItems,
    totalFiltered,
    totalPages,
    currentPage,
  };
}
