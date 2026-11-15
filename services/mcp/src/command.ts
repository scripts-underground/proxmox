import type { Detail, Manifest } from './data';
import { ToolError } from './data';
import { checkCompatibility, resolveValues } from './variables';
import { compare } from './search';
export const MOVING_MAIN_NOTICE = "Revision pins this catalogue and validation snapshot only. The command fetches the installer and framework from the selected mirror's current main branch when run; downloaded code may differ from the inspected snapshot. REPO_BASE intentionally remains on main so installed containers continue receiving framework and update changes.";
export function quote(value: string): string { return `'${value.replace(/'/g, "'\\''")}'`; }
export function buildCommand(detail: Detail, manifest: Manifest, mirror: 'github' | 'codeberg', values: Record<string, string>) {
  const resolved = resolveValues(detail.variables, values);
  const compatibility = checkCompatibility(detail.compatibility, resolved.effective_values);
  resolved.errors.push(...compatibility.errors); resolved.warnings.push(...compatibility.warnings, MOVING_MAIN_NOTICE);
  const base = manifest.mirrors[mirror]?.url;
  if (!base || !/^https:\/\//.test(base)) throw new ToolError('upstream_unavailable', 'Mirror base is not available.');
  const assignments = Object.entries(resolved.emitted).sort(([a], [b]) => compare(a, b)).map(([k, v]) => `${k}=${quote(v)}`);
  const command = [`mode='default'`, ...assignments, `REPO_BASE=${quote(base)}`, `bash -c "$(curl -fsSL ${quote(`${base}/${detail.source.path}`)})"`].join(' ');
  return { valid: resolved.errors.length === 0, command: resolved.errors.length ? null : command,
    effective_values: resolved.effective_values, errors: resolved.errors, warnings: resolved.warnings,
    requested_selection: resolved.requested_selection ?? null, effective_selection: resolved.effective_selection ?? null,
    execution_context: detail.execution_context, revision: manifest.revision, installer_tracking_ref: 'main', installer_pinned: false };
}
