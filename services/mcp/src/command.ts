import installCommand from '../../../_data/install-command.json';
import type { Detail, Manifest } from './data';
import { ToolError } from './data';
import { checkCompatibility, resolveValues } from './variables';
import { compare } from './search';
export const MOVING_MAIN_NOTICE = 'Revision pins catalogue/validation, not downloads: installer/framework follow mirror main and may differ from inspected code. Installed update code is frozen; later REPO_BASE-relative fetches use main.';
export function quote(value: string): string { return `'${value.replace(/'/g, "'\\''")}'`; }
export function renderInstallCommand(base: string, path: string): string {
  return installCommand.template.replace(/%\{(base|path)\}/g, (_, field) => quote(field === 'base' ? base : path));
}
export function prepareCommand(detail: Detail, manifest: Manifest, mirror: string | undefined, values: Record<string, string>) {
  const resolved = resolveValues(detail.variables, values);
  const compatibility = checkCompatibility(detail.compatibility, resolved.effective_values);
  resolved.errors.push(...compatibility.errors); resolved.warnings.push(...compatibility.warnings);
  resolved.notices.push(MOVING_MAIN_NOTICE);
  if (resolved.effective_selection) resolved.warnings.push(`Git checkout: ${resolved.effective_selection.mode} ${resolved.effective_selection.value}.`);
  const name = mirror ?? 'github';
  if (!Object.hasOwn(manifest.mirrors, name)) {
    const validNames = Object.keys(manifest.mirrors).sort().join(', ');
    throw new ToolError('invalid_value', `Unknown mirror. Valid mirrors: ${validNames}.`);
  }
  const base = manifest.mirrors[name].url;
  if (!base || !/^https:\/\//.test(base)) throw new ToolError('upstream_unavailable', 'Mirror base is not available.');
  const assignments = Object.entries(resolved.emitted).sort(([a], [b]) => compare(a, b)).map(([k, v]) => `${k}=${quote(v)}`);
  const command = [`mode='default'`, ...assignments, renderInstallCommand(base, detail.source.path)].join(' ');
  return { ...resolved, valid: resolved.errors.length === 0, command: resolved.errors.length ? null : command,
    errors: resolved.errors.map(error => ({ ...error,
      guidance: error.code === 'unknown_variable' ? 'Use get_script_variables with scope="all" to discover accepted names.'
        : `Read get_script_variables with names=${JSON.stringify(error.variables ?? [error.variable])} for defaults and constraints.` })),
    requested_selection: resolved.requested_selection ?? null, effective_selection: resolved.effective_selection ?? null,
    installer_tracking_ref: 'main' as const, installer_pinned: false as const,
    execution_context: detail.execution_context, revision: manifest.revision };
}
export function commandProjection(prepared: ReturnType<typeof prepareCommand>, includeDetails = false) {
  const { effective_values, emitted, requested_selection, effective_selection, installer_tracking_ref, installer_pinned,
    notices, execution_context, ...compact } = prepared;
  return { ...compact, ...(includeDetails ? { effective_values, requested_selection, effective_selection, installer_tracking_ref, installer_pinned, notices, execution_context } : {}) };
}
export function buildCommand(detail: Detail, manifest: Manifest, mirror: string | undefined, values: Record<string, string>, includeDetails = false) {
  return commandProjection(prepareCommand(detail, manifest, mirror, values), includeDetails);
}
