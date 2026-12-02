import { CLIPNOTE_ROUTES, type ClipNoteApi } from '../../shared/clipnote';

type RequestBody<Endpoint extends keyof ClipNoteApi> =
  ClipNoteApi[Endpoint] extends { body: infer Body } ? [body: Body] : [];

export async function api<Endpoint extends keyof ClipNoteApi>(
  endpoint: Endpoint,
  ...[body]: RequestBody<Endpoint>
): Promise<ClipNoteApi[Endpoint]['response']> {
  const { method, path } = CLIPNOTE_ROUTES[endpoint];
  const response = await fetch(path, {
    method, credentials: 'same-origin', headers: { 'Content-Type': 'application/json' },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const data = await response.json() as ClipNoteApi[Endpoint]['response'] & { error?: string };
  if (!response.ok) throw new Error(data.error || '连接失败，请重试');
  return data;
}
