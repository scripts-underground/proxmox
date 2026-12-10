import { ToolError, type Entry } from './data';
import { resultSize, RESULT_BUDGET } from './results';
import { excerpt, type Truncation } from './prose';

interface Cursor { revision: string; offset: number; scope: string }
export function encodeCursor(revision: string, offset: number, scope: string): string {
  const bytes = new TextEncoder().encode(JSON.stringify({ revision, offset, scope }));
  return btoa(String.fromCharCode(...bytes));
}
function invalidCursor(): ToolError {
  return new ToolError('invalid_value', 'Invalid cursor or changed query. Restart pagination.');
}
export function assertCursorScope(cursor: Cursor | undefined, scope: string) {
  if (cursor && cursor.scope !== scope) throw invalidCursor();
}
export function decodeCursor(cursor: string | undefined, scope?: string): Cursor | undefined {
  if (!cursor) return;
  try {
    const value = JSON.parse(new TextDecoder().decode(Uint8Array.from(atob(cursor), c => c.charCodeAt(0))));
    if (typeof value.revision !== 'string' || !/^[a-f0-9]{16}$/.test(value.revision) || !Number.isSafeInteger(value.offset) || value.offset < 0 || typeof value.scope !== 'string') throw new Error();
    if (scope !== undefined) assertCursorScope(value, scope);
    return value;
  } catch { throw invalidCursor(); }
}
export function summary({ id, slug, title, description, tags }: Entry, revision: string) {
  const snippet = excerpt(description, 160);
  const truncated: Truncation[] = snippet === description ? [] : [{ field: 'snippet', follow_up: { tool: 'get_script', args: { type: 'lxc', slug, revision } } }];
  return { id, slug, title, tags, snippet, ...(truncated.length ? { truncated } : {}) };
}
export function page<T, E extends Record<string, unknown> = Record<string, unknown>>(items: T[], offset: number, limit: number, revision: string, scope: string, extra: E = {} as E) {
  return windowPage(items, offset, limit, revision, scope, rows => ({ ...extra, items: rows, total: items.length }));
}
export function windowPage<T, R extends Record<string, unknown>>(items: T[], offset: number, limit: number, revision: string, scope: string, render: (rows: T[], pagination: { next_cursor: string | null; revision: string }, recover: boolean) => R) {
  let count = Math.min(limit, Math.max(0, items.length - offset));
  for (;;) {
    const pagination = { next_cursor: offset + count < items.length ? encodeCursor(revision, offset + count, scope) : null, revision };
    const data = { ...render(items.slice(offset, offset + count), pagination, count <= 1), ...pagination };
    if (resultSize(data) <= RESULT_BUDGET) return data;
    if (count <= 1) throw new ToolError('result_too_large', 'A single entry exceeds the response budget.');
    count--;
  }
}
