import type { Detail, Manifest } from './data';
import { ToolError } from './data';
import { checkCompatibility, resolveValues } from './variables';
import { compare } from './search';
export const MOVING_MAIN_NOTICE = 'Revision pins catalogue/validation, not downloads: installer/framework follow mirror main and may differ from inspected code. Installed update code is frozen; later REPO_BASE-relative fetches use main.';
export function quote(value: string): string { return `'${value.replace(/'/g, "'\\''")}'`; }
export function prepareCommand(detail: Detail, manifest: Manifest, mirror: string, values: Record<string, string>) {
  const resolved = resolveValues(detail.variables, values);
  const compatibility = checkCompatibility(detail.compatibility, resolved.effective_values);
  resolved.errors.push(...compatibility.errors); resolved.warnings.push(...compatibility.warnings, MOVING_MAIN_NOTICE);
  if (resolved.effective_selection) resolved.warnings.push(`Git checkout: ${resolved.effective_selection.mode} ${resolved.effective_selection.value}.`);
  const base = manifest.mirrors[mirror]?.url;
  if (!base || !/^https:\/\//.test(base)) throw new ToolError('upstream_unavailable', 'Mirror base is not available.');
  const assignments = Object.entries(resolved.emitted).sort(([a], [b]) => compare(a, b)).map(([k, v]) => `${k}=${quote(v)}`);
  const command = [`mode='default'`, ...assignments, `REPO_BASE=${quote(base)}`, `bash -c "$(curl -fsSL ${quote(`${base}/${detail.source.path}`)})"`].join(' ');
  return { ...resolved, valid: resolved.errors.length === 0, command: resolved.errors.length ? null : command,
    errors: resolved.errors.map(error => ({ ...error,
      guidance: error.code === 'unknown_variable' ? 'Use get_script_variables with scope="all" to discover accepted names.'
        : `Read get_script_variables with names=${JSON.stringify(error.variables ?? [error.variable])} for defaults and constraints.` })),
    requested_selection: resolved.requested_selection ?? null, effective_selection: resolved.effective_selection ?? null,
    installer_tracking_ref: 'main' as const, installer_pinned: false as const,
    execution_context: detail.execution_context, revision: manifest.revision };
}
export function commandProjection(prepared: ReturnType<typeof prepareCommand>, includeDetails = false) {
  const { effective_values, emitted, requested_selection, effective_selection, installer_tracking_ref, installer_pinned, ...compact } = prepared;
  return { ...compact, ...(includeDetails ? { effective_values, requested_selection, effective_selection, installer_tracking_ref, installer_pinned } : {}) };
}
export function buildCommand(detail: Detail, manifest: Manifest, mirror: string, values: Record<string, string>, includeDetails = false) {
  return commandProjection(prepareCommand(detail, manifest, mirror, values), includeDetails);
}
