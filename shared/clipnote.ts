export const MIN_PASSWORD_LENGTH = 12;
export const MAX_PASSWORD_LENGTH = 20;
export const LOGIN_FAILURE_LIMIT = 3;
export const INITIAL_LOCKOUT_HOURS = 4;
export const REMEMBER_SESSION_DAYS = 30;
export const MAX_CONTENT_LENGTH = 5000;
export const MAX_ITEMS_PER_ACCOUNT = 1000;

export interface ClipboardItem {
  id: string;
  content: string;
  category: string;
  tags: string[];
  favorite: boolean;
  createdAt: string; // ISO string
}

export interface UserAccount {
  username: string;
  categories: string[];
  items: ClipboardItem[];
  createdAt: string;
}

export interface ValidationResult {
  valid: boolean;
  error?: string;
}

export const DEFAULT_CATEGORY = '未分类';
export const INITIAL_CATEGORIES = [DEFAULT_CATEGORY, '代码片段', '终端命令', '常用链接', '文案灵感'] as const;
export const MAX_CATEGORY_LENGTH = 16;
export const MAX_CATEGORIES_PER_ACCOUNT = 100;
export const MAX_TAG_LENGTH = 24;
export const MAX_TAGS_PER_ITEM = 100;

export function categoryNameKey(name: string): string {
  return name.toLowerCase();
}

export function categoryNameIssue(name: unknown): 'empty' | 'length' | 'reserved' | null {
  if (typeof name !== 'string' || !name.trim()) return 'empty';
  if (name.length > MAX_CATEGORY_LENGTH) return 'length';
  if (['全部', '收藏', 'ALL', 'FAVORITES'].includes(name)) return 'reserved';
  return null;
}

export type AuthMode = 'login' | 'register';

export interface AuthRequest {
  username: string;
  password: string;
  remember: boolean;
}

export interface SessionData {
  account: UserAccount;
  revision: number;
  remember: boolean;
}

export type WorkspaceUpdate = Pick<UserAccount, 'categories' | 'items'> & { revision: number };
export type WorkspaceRevision = Pick<WorkspaceUpdate, 'revision'>;

export interface ClipNoteApi {
  session: { response: SessionData | null };
  login: { body: AuthRequest; response: SessionData };
  register: { body: AuthRequest; response: SessionData };
  logout: { response: { ok: true } };
  workspace: { body: WorkspaceUpdate; response: WorkspaceRevision };
}

export const CLIPNOTE_API_PREFIX = '/api';
export const CLIPNOTE_ROUTES = {
  session: { method: 'GET', path: CLIPNOTE_API_PREFIX + '/session' },
  login: { method: 'POST', path: CLIPNOTE_API_PREFIX + '/login' },
  register: { method: 'POST', path: CLIPNOTE_API_PREFIX + '/register' },
  logout: { method: 'POST', path: CLIPNOTE_API_PREFIX + '/logout' },
  workspace: { method: 'PUT', path: CLIPNOTE_API_PREFIX + '/workspace' },
} as const satisfies Record<keyof ClipNoteApi, { method: string; path: string }>;

export function normalizeUsername(username: string): string {
  return username.trim().toLowerCase();
}

export function validateUsername(username: string): ValidationResult {
  const trimmed = username.trim();
  if (!trimmed) {
    return { valid: false, error: '请输入用户名或邮箱' };
  }
  if (trimmed.includes('@')) {
    if (trimmed.length > 254 || !/^[^\s@]+@[^\s@.]+(?:\.[^\s@.]+)+$/.test(trimmed)) {
      return { valid: false, error: '请输入有效邮箱地址（最多 254 个字符）' };
    }
    return { valid: true };
  }
  if (trimmed.length < 3 || trimmed.length > 24) {
    return { valid: false, error: '账号名称长度需为 3-24 个字符' };
  }
  if (!/^[a-zA-Z0-9_\-\u4e00-\u9fa5]+$/.test(trimmed)) {
    return { valid: false, error: '账号仅支持字母、数字、中文、下划线与连字符' };
  }
  return { valid: true };
}

export function validatePassword(password: string): ValidationResult {
  if (!password) {
    return { valid: false, error: `请输入密码（${MIN_PASSWORD_LENGTH}-${MAX_PASSWORD_LENGTH} 个字符）` };
  }
  if (password.length < MIN_PASSWORD_LENGTH || password.length > MAX_PASSWORD_LENGTH) {
    return {
      valid: false,
      error: `密码长度必须为 ${MIN_PASSWORD_LENGTH}-${MAX_PASSWORD_LENGTH} 个字符（当前 ${password.length} 个字符）`,
    };
  }
  return { valid: true };
}

const boundedText = (value: unknown, max: number): value is string =>
  typeof value === 'string' && value.trim().length > 0 && value.length <= max;

function validItem(value: unknown, categories: string[]): value is ClipboardItem {
  if (!value || typeof value !== 'object') return false;
  const { id, content, category, favorite, createdAt, tags } = value as Partial<Record<keyof ClipboardItem, unknown>>;
  return boundedText(id, 100) && boundedText(content, MAX_CONTENT_LENGTH) &&
    typeof category === 'string' && categories.includes(category) &&
    typeof favorite === 'boolean' && typeof createdAt === 'string' &&
    createdAt.length <= 40 && Number.isFinite(Date.parse(createdAt)) &&
    Array.isArray(tags) && tags.length <= MAX_TAGS_PER_ITEM && tags.every(tag => boundedText(tag, MAX_TAG_LENGTH));
}

export function validWorkspace(value: unknown): value is WorkspaceUpdate {
  if (!value || typeof value !== 'object') return false;
  const { revision, categories, items } = value as Partial<Record<keyof WorkspaceUpdate, unknown>>;
  if (typeof revision !== 'number' || !Number.isSafeInteger(revision) || revision < 0 ||
      !Array.isArray(categories) || !Array.isArray(items)) return false;
  if (!categories.length || categories.length > MAX_CATEGORIES_PER_ACCOUNT || !categories.includes(DEFAULT_CATEGORY) ||
      !categories.every(category => categoryNameIssue(category) === null) ||
      new Set(categories.map(categoryNameKey)).size !== categories.length) return false;
  return items.length <= MAX_ITEMS_PER_ACCOUNT && items.every(item => validItem(item, categories)) &&
    new Set(items.map(item => item.id)).size === items.length;
}
