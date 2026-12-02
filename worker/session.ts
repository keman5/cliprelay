import {
  INITIAL_CATEGORIES, INITIAL_LOCKOUT_HOURS, LOGIN_FAILURE_LIMIT, MAX_PASSWORD_LENGTH,
  MIN_PASSWORD_LENGTH, REMEMBER_SESSION_DAYS, normalizeUsername, validatePassword, validateUsername,
  type AuthMode, type AuthRequest,
} from '../shared/clipnote';
import { fail, json, readJSON } from './response';
import { readWorkspace } from './workspace';

interface User {
  id: string;
  password_hash: string;
  salt: string;
  locked_until: number;
}
const encoder = new TextEncoder();
const hex = (bytes: ArrayBuffer | Uint8Array) => Array.from(new Uint8Array(bytes), b => b.toString(16).padStart(2, '0')).join('');
const random = () => hex(crypto.getRandomValues(new Uint8Array(32)));
const digest = async (value: string) => hex(await crypto.subtle.digest('SHA-256', encoder.encode(value)));
export async function hashPassword(password: string, salt: string) {
  const key = await crypto.subtle.importKey('raw', encoder.encode(password), 'PBKDF2', false, ['deriveBits']);
  return hex(await crypto.subtle.deriveBits({ name: 'PBKDF2', hash: 'SHA-256', salt: encoder.encode(salt), iterations: 100000 }, key, 256));
}
const day = 86_400_000;
const rememberDuration = REMEMBER_SESSION_DAYS * day;

function cookie(token: string, remember: boolean, clear = false) {
  return `__Host-clipnote=${token}; Path=/; HttpOnly; Secure; SameSite=Lax${clear ? '; Max-Age=0' : remember ? `; Max-Age=${rememberDuration / 1000}` : ''}`;
}
async function tokenHash(request: Request) {
  const token = request.headers.get('Cookie')?.match(/(?:^|;\s*)__Host-clipnote=([a-f0-9]{64})(?:;|$)/)?.[1];
  return token ? digest(token) : '';
}
async function startSession(request: Request, db: D1Database, userId: string, remember: boolean) {
  const token = random();
  const now = Date.now();
  const oldHash = await tokenHash(request);
  const results = await db.batch([
    db.prepare('DELETE FROM sessions WHERE expires_at <= ? OR token_hash = ?').bind(now, oldHash),
    db.prepare('INSERT INTO sessions (token_hash, user_id, expires_at, remember) SELECT ?, id, ?, ? FROM users WHERE id = ? AND locked_until <= ?').bind(await digest(token), now + (remember ? rememberDuration : day), remember ? 1 : 0, userId, now),
  ]);
  if (!results[1].meta.changes) return fail('账号登录已暂停，请稍后重试', 429);
  const workspace = await readWorkspace(db, userId, remember);
  if (!workspace) return fail('登录已过期，请重新登录', 401);
  return json(workspace, 200, { 'Set-Cookie': cookie(token, remember) });
}
export async function authenticate(request: Request, mode: AuthMode, db: D1Database, limiter: RateLimit) {
  const limit = await limiter.limit({ key: request.headers.get('CF-Connecting-IP') || 'local' });
  if (!limit.success) return fail('操作过于频繁，请一分钟后重试', 429);
  const payload = await readJSON(request);
  if (!payload || typeof payload !== 'object') return fail('账号信息无效');
  const body = payload as Partial<Record<keyof AuthRequest, unknown>>;
  if (typeof body.username !== 'string' || typeof body.password !== 'string' || typeof body.remember !== 'boolean') {
    return fail('账号信息无效');
  }
  const { username, password, remember } = body;
  const usernameCheck = validateUsername(username);
  if (!usernameCheck.valid) return fail(usernameCheck.error!);
  if (mode === 'register' && !validatePassword(password).valid) return fail(`密码需 ${MIN_PASSWORD_LENGTH}-${MAX_PASSWORD_LENGTH} 个字符`);
  if (!password || password.length > 1000) return fail('请输入有效密码');
  const key = normalizeUsername(username);
  const user = await db.prepare('SELECT id, password_hash, salt, locked_until FROM users WHERE username = ?').bind(key).first<User>();
  if (mode === 'register') {
    if (user) return fail('该账号已被注册，不可重复注册', 409);
    const salt = random();
    const id = crypto.randomUUID();
    const created = new Date().toISOString();
    const result = await db.prepare('INSERT INTO users (id, username, display_name, password_hash, salt, categories, created_at) VALUES (?, ?, ?, ?, ?, ?, ?) ON CONFLICT(username) DO NOTHING')
      .bind(id, key, username.trim(), await hashPassword(password, salt), salt, JSON.stringify(INITIAL_CATEGORIES), created).run();
    if (!result.meta.changes) return fail('该账号已被注册，不可重复注册', 409);
    return startSession(request, db, id, remember);
  } else {
    if (!user) { await hashPassword(password, 'unknown-account'); return fail('账号或密码错误', 401); }
    const paused = (until: number) => json({ error: `登录已暂停，请于 ${new Date(until).toLocaleString('zh-CN', { timeZone: 'Asia/Shanghai', hour12: false })}（北京时间）后重试`, retryAt: until }, 429, { 'Retry-After': String(Math.max(1, Math.ceil((until - Date.now()) / 1000))) });
    if (user.locked_until > Date.now()) return paused(user.locked_until);
    if (await hashPassword(password, user.salt) !== user.password_hash) {
      // shortcut: cap at JavaScript's last valid date; revisit if dates beyond year 275760 are needed.
      const results = await db.batch([
        db.prepare(`UPDATE users SET failed_attempts = failed_attempts + 1,
          locked_until = CASE WHEN failed_attempts >= ? THEN MIN(8640000000000000, ? + ? * (1 << MIN(lock_level, 30))) ELSE 0 END,
          lock_level = CASE WHEN failed_attempts >= ? THEN MIN(lock_level + 1, 31) ELSE lock_level END
          WHERE id = ? AND locked_until <= ?`).bind(LOGIN_FAILURE_LIMIT - 1, Date.now(), INITIAL_LOCKOUT_HOURS * 3_600_000,
          LOGIN_FAILURE_LIMIT - 1, user.id, Date.now()),
        db.prepare('SELECT locked_until FROM users WHERE id = ?').bind(user.id),
      ]);
      const until = (results[1].results[0] as { locked_until: number }).locked_until;
      if (until > Date.now()) return paused(until);
      return fail(`账号或密码错误，连续输错 ${LOGIN_FAILURE_LIMIT} 次暂停登录 ${INITIAL_LOCKOUT_HOURS} 小时，之后每次输错暂停时间翻倍`, 401);
    }
    const reset = await db.prepare('UPDATE users SET failed_attempts = 0, lock_level = 0, locked_until = 0 WHERE id = ? AND locked_until <= ?').bind(user.id, Date.now()).run();
    if (!reset.meta.changes) return fail('账号登录已暂停，请稍后重试', 429);
  }
  return startSession(request, db, user.id, remember);
}

export async function logout(request: Request, db: D1Database) {
  const hash = await tokenHash(request);
  await db.prepare('DELETE FROM sessions WHERE token_hash = ?').bind(hash).run();
  return json({ ok: true }, 200, { 'Set-Cookie': cookie('', false, true) });
}

export async function activeSession(request: Request, db: D1Database) {
  const hash = await tokenHash(request);
  return db.prepare('SELECT users.id, sessions.remember FROM sessions JOIN users ON users.id = sessions.user_id WHERE token_hash = ? AND expires_at > ?')
    .bind(hash, Date.now()).first<{ id: string; remember: number }>();
}
