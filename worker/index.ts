import { CLIPNOTE_API_PREFIX, CLIPNOTE_ROUTES, validWorkspace } from '../shared/clipnote';
import { fail, InvalidRequestJSON, json, readJSON } from './response';
import { activeSession, authenticate, logout } from './session';
import { readWorkspace, saveWorkspace } from './workspace';

interface Env {
  DB: D1Database;
  ASSETS: Fetcher;
  AUTH_LIMITER: RateLimit;
}

async function api(request: Request, env: Env, url: URL) {
  const matches = (endpoint: keyof typeof CLIPNOTE_ROUTES) => {
    const route = CLIPNOTE_ROUTES[endpoint];
    return request.method === route.method && url.pathname === route.path;
  };
  if (request.method !== 'GET') {
    if (request.headers.get('Origin') !== url.origin) return fail('请求来源无效', 403);
    if (!request.headers.get('Content-Type')?.startsWith('application/json')) return fail('请使用 JSON 请求', 415);
  }
  if (matches('register')) return authenticate(request, 'register', env.DB, env.AUTH_LIMITER);
  if (matches('login')) return authenticate(request, 'login', env.DB, env.AUTH_LIMITER);
  if (matches('logout')) return logout(request, env.DB);
  const session = await activeSession(request, env.DB);
  if (matches('session')) return json(session ? await readWorkspace(env.DB, session.id, !!session.remember) : null);
  if (!session) return fail('登录已过期，请重新登录', 401);
  if (matches('workspace')) {
    const body = await readJSON(request);
    if (!validWorkspace(body)) return fail('剪切板数据无效或超出容量上限');
    const saved = await saveWorkspace(env.DB, session.id, body);
    return saved ? json(saved) : fail('云端数据已有更新，请重新加载后再操作', 409);
  }
  return fail('接口不存在', 404);
}
export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    try {
      if (!url.pathname.startsWith(CLIPNOTE_API_PREFIX + '/')) return env.ASSETS.fetch(request);
      if (Number(request.headers.get('Content-Length')) > 20000000) return fail('请求内容过大', 413);
      return await api(request, env, url);
    } catch (error) {
      if (error instanceof InvalidRequestJSON) return fail('请求 JSON 无效');
      console.error('ClipNote API error', { status: 503 });
      return fail('服务暂时不可用，请稍后重试', 503);
    }
  },
} satisfies ExportedHandler<Env>;
