import { validWorkspace } from '../shared/clipnote';
import { fail, json } from './response';
import { activeSession, authenticate, logout } from './session';
import { readWorkspace, saveWorkspace } from './workspace';

interface Env {
  DB: D1Database;
  ASSETS: Fetcher;
  AUTH_LIMITER: RateLimit;
}

async function api(request: Request, env: Env) {
  const path = new URL(request.url).pathname;
  if (request.method !== 'GET') {
    if (request.headers.get('Origin') !== new URL(request.url).origin) return fail('请求来源无效', 403);
    if (!request.headers.get('Content-Type')?.startsWith('application/json')) return fail('请使用 JSON 请求', 415);
  }
  if ((path === '/api/register' || path === '/api/login') && request.method === 'POST') {
    return authenticate(request, path === '/api/register' ? 'register' : 'login', env.DB, env.AUTH_LIMITER);
  }
  if (path === '/api/logout' && request.method === 'POST') return logout(request, env.DB);
  const session = await activeSession(request, env.DB);
  if (path === '/api/session' && request.method === 'GET') return json(session ? await readWorkspace(env.DB, session.id, !!session.remember) : null);
  if (!session) return fail('登录已过期，请重新登录', 401);
  if (path === '/api/workspace' && request.method === 'PUT') {
    const body = await request.json();
    if (!validWorkspace(body)) return fail('剪切板数据无效或超出容量上限');
    const saved = await saveWorkspace(env.DB, session.id, body);
    return saved ? json(saved) : fail('云端数据已有更新，请重新加载后再操作', 409);
  }
  return fail('接口不存在', 404);
}
export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    try {
      const url = new URL(request.url);
      if (url.pathname.startsWith('/api/')) {
        if (Number(request.headers.get('Content-Length')) > 20000000) return fail('请求内容过大', 413);
        return await api(request, env);
      }
      return env.ASSETS.fetch(request);
    } catch (error) {
      if (error instanceof SyntaxError) return fail('请求 JSON 无效');
      console.error('ClipNote API error', error instanceof Error ? error.message : 'unknown');
      return fail('服务暂时不可用，请稍后重试', 503);
    }
  },
} satisfies ExportedHandler<Env>;
