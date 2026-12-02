import type { ClipboardItem, SessionData, WorkspaceRevision, WorkspaceUpdate } from '../shared/clipnote';

interface WorkspaceOwner {
  display_name: string;
  categories: string;
  revision: number;
  created_at: string;
}

export async function readWorkspace(db: D1Database, userId: string, remember: boolean): Promise<SessionData | null> {
  // Read metadata and items in one D1 transaction, so the returned revision describes these items.
  const [owners, rows] = await db.batch([
    db.prepare('SELECT display_name, categories, revision, created_at FROM users WHERE id = ?').bind(userId),
    db.prepare('SELECT data FROM items WHERE user_id = ? ORDER BY id').bind(userId),
  ]);
  const owner = owners.results[0] as WorkspaceOwner | undefined;
  if (!owner) return null;
  const items = (rows.results as { data: string }[]).map(row => JSON.parse(row.data) as ClipboardItem)
    .sort((a, b) => b.createdAt.localeCompare(a.createdAt));
  return {
    account: { username: owner.display_name, categories: JSON.parse(owner.categories), items, createdAt: owner.created_at },
    revision: owner.revision,
    remember,
  };
}

export async function saveWorkspace(db: D1Database, userId: string, update: WorkspaceUpdate): Promise<WorkspaceRevision | null> {
  const { revision, categories, items } = update;
  const before = await db.prepare('SELECT id, data FROM items WHERE user_id = ?')
    .bind(userId).all<{ id: string; data: string }>();
  // Guard every write by the same revision so a stale tab cannot overwrite newer data.
  const revisionGuard = 'EXISTS (SELECT 1 FROM users WHERE id = ? AND revision = ?)';
  const revisionParams = [userId, revision];
  const next = new Map(items.map(item => [item.id, JSON.stringify(item)]));
  const previous = new Map(before.results.map(row => [row.id, row.data]));
  const writes: D1PreparedStatement[] = [];

  const removed = [...previous.keys()].filter(id => !next.has(id));
  if (removed.length) {
    writes.push(db.prepare(
      'DELETE FROM items WHERE user_id = ? AND id IN (SELECT value FROM json_each(?)) AND ' + revisionGuard,
    ).bind(userId, JSON.stringify(removed), ...revisionParams));
  }

  const changed = items.filter(item => previous.get(item.id) !== next.get(item.id));
  const batchSize = 50;
  for (let offset = 0; offset < changed.length; offset += batchSize) {
    writes.push(db.prepare(
      "INSERT INTO items (user_id, id, data) SELECT ?, json_extract(value, '$.id'), value FROM json_each(?) " +
      'WHERE ' + revisionGuard + ' ON CONFLICT(user_id, id) DO UPDATE SET data = excluded.data',
    ).bind(userId, JSON.stringify(changed.slice(offset, offset + batchSize)), ...revisionParams));
  }

  writes.push(db.prepare('UPDATE users SET categories = ?, revision = revision + 1 WHERE id = ? AND revision = ?')
    .bind(JSON.stringify(categories), ...revisionParams));
  const results = await db.batch(writes);
  return results.at(-1)?.meta.changes ? { revision: revision + 1 } : null;
}
