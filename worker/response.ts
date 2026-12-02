export const json = (data: unknown, status = 200, headers: HeadersInit = {}) => Response.json(data, { status, headers: { 'Cache-Control': 'no-store', ...headers } });
export const fail = (error: string, status = 400) => json({ error }, status);

export class InvalidRequestJSON extends Error {}

export async function readJSON(request: Request): Promise<unknown> {
  try {
    return await request.json();
  } catch (error) {
    if (error instanceof SyntaxError) throw new InvalidRequestJSON();
    throw error;
  }
}
