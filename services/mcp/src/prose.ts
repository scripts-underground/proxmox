// Only display prose is recoverably shortened. Identities, defaults, domains,
// rules, commands and source are never passed to this function.
import { resultSize, RESULT_BUDGET } from './results';
export const TRUNCATED = ' [truncated]';
export interface FollowUp { tool: string; args: Record<string, unknown> }
export interface Truncation { field: string; follow_up: FollowUp }
export function excerpt(text: string, length: number) {
  const chars = Array.from(text);
  return chars.length <= length ? text : chars.slice(0, Math.max(0, length - TRUNCATED.length)).join('') + TRUNCATED;
}
export interface ProseField { object: Record<string, unknown>; key: string; field: string; follow_up: FollowUp }
export function fitProse<T extends Record<string, unknown>>(output: T, fields: ProseField[]): T & { truncated?: Truncation[] } {
  const data: T & { truncated?: Truncation[] } = output;
  for (const { object, key, field, follow_up } of fields) {
    if (resultSize(data) <= RESULT_BUDGET) break;
    const original = object[key];
    if (typeof original !== 'string') continue;
    let length = Array.from(original).length;
    if (length <= TRUNCATED.length) continue;
    data.truncated = [...(data.truncated ?? []), { field, follow_up }];
    do {
      length = Math.max(TRUNCATED.length, Math.floor(length / 2));
      object[key] = excerpt(original, length);
    } while (length > TRUNCATED.length && resultSize(data) > RESULT_BUDGET);
  }
  return data;
}
