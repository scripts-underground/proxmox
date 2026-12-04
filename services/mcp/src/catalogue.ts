import { ToolError, type Entry } from './data';
import { resultSize, RESULT_BUDGET } from './results';

interface Cursor { revision: string; offset: number; scope: string }
export function encodeCursor(revision: string, offset: number, scope: string): string {
  const bytes = new TextEncoder().encode(JSON.stringify({ revision, offset, scope }));
  return btoa(String.fromCharCode(...bytes));
}
export function decodeCursor(cursor: string | undefined, scope: string): Cursor | undefined {
  if (!cursor) return;
  try {
    const value = JSON.parse(new TextDecoder().decode(Uint8Array.from(atob(cursor), c => c.charCodeAt(0))));
    if (!/^[a-f0-9]{16}$/.test(value.revision) || !Number.isSafeInteger(value.offset) || value.offset < 0 || value.scope !== scope) throw new Error();
    return value;
  } catch { throw new ToolError('invalid_value', 'Invalid cursor or changed query. Restart pagination.'); }
}
export function search(entries: Entry[], query = '', tags: string[] = []): Entry[] {
  const q = query.trim().toLowerCase();
  const rank = (s: Entry) => s.title.toLowerCase() === q ? 0 : s.title.toLowerCase().includes(q) ? 1 : 2;
  return entries.filter(s => tags.every(t => s.tags.includes(t)) && (!q || [s.title, s.slug, s.description, ...s.tags].some(v => v.toLowerCase().includes(q))))
    .sort((a, b) => rank(a) - rank(b) || a.title.localeCompare(b.title) || a.slug.localeCompare(b.slug));
}
export function summary({ id, slug, title, description, tags, url }: Entry) {
  return { id, slug, title, description, tags, url };
}
export function page<T>(items: T[], offset: number, limit: number, revision: string, scope: string, extra: Record<string, unknown> = {}) {
  let count = Math.min(limit, Math.max(0, items.length - offset));
  for (;;) {
    const data = { ...extra, items: items.slice(offset, offset + count), total: items.length,
      next_cursor: offset + count < items.length ? encodeCursor(revision, offset + count, scope) : null, revision };
    if (resultSize(data) <= RESULT_BUDGET) return data;
    if (count <= 1) throw new ToolError('result_too_large', 'A single entry exceeds the response budget.');
    count--;
  }
}
