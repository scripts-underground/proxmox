import { ToolError } from './data';
export const SERVER_INFO = { name: 'proxmox-mcp', version: '0.1.0' };
export const RESULT_BUDGET = 24 * 1024;
export function result(data: Record<string, unknown>, isError = false) {
  return { structuredContent: data, content: [{ type: 'text' as const, text: JSON.stringify(data) }], ...(isError ? { isError: true } : {}) };
}
export function resultTextBytes({ content }: { content: readonly { type: string; text?: string }[] }): number {
  const encoder = new TextEncoder();
  return content.reduce((bytes, item) =>
    bytes + (item.type === 'text' && item.text !== undefined ? encoder.encode(item.text).length : 0), 0);
}
export function resultSize(data: Record<string, unknown>): number {
  // Include the actual SDK 2.4 modern wire envelope, not just handler data.
  return new TextEncoder().encode(JSON.stringify({ ...result(data), resultType: 'complete',
    _meta: { 'io.modelcontextprotocol/serverInfo': SERVER_INFO } })).length;
}
export function budget(data: Record<string, unknown>) {
  if (resultSize(data) > RESULT_BUDGET) throw new ToolError('result_too_large', 'Result exceeds 24 KiB. Request a smaller page or source chunk.');
  return result(data);
}
