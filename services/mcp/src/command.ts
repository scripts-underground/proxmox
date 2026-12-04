import type { Detail, Manifest } from './data';
import { ToolError } from './data';
import { resolveValues } from './variables';
export function quote(value: string): string { return `'${value.replace(/'/g, "'\\''")}'`; }
export function buildCommand(detail: Detail, manifest: Manifest, mirror: 'github' | 'codeberg', values: Record<string, string>) {
  const resolved = resolveValues(detail.variables, values);
  const base = manifest.mirrors[mirror]?.url;
  if (!base || !/^https:\/\//.test(base)) throw new ToolError('upstream_unavailable', 'Mirror base is not available.');
  const assignments = Object.entries(resolved.emitted).sort(([a], [b]) => a.localeCompare(b)).map(([k, v]) => `${k}=${quote(v)}`);
  const command = [`mode='default'`, ...assignments, `REPO_BASE=${quote(base)}`, `bash -c "$(curl -fsSL ${quote(`${base}/${detail.source.path}`)})"`].join(' ');
  return { valid: resolved.errors.length === 0, command: resolved.errors.length ? null : command,
    effective_values: resolved.effective_values, errors: resolved.errors, warnings: resolved.warnings,
    execution_context: detail.execution_context, revision: manifest.revision };
}
