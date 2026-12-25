import { ToolError, type Detail, type FrameworkDocument, type JsonObject, type Manifest, type SectionDocument } from './data';
import { prepareCommand, commandProjection } from './command';
import { projectVariables } from './projection';
import { encodeCursor, planSummary } from './catalogue';
import { resultSize, RESULT_BUDGET } from './results';
import { fitProse, type ProseField } from './prose';

export const variableScope = (slug: string, scope = 'script', names?: string[], dynamic = false, evidence = false) =>
  JSON.stringify(['variables', slug, scope, names, dynamic, evidence]);

export function deploymentSummary(detail: Detail, includeDetails = false) {
  if (!detail.deployment) return { authored: { status: 'not_authored' } };
  if (includeDetails) return detail.deployment;
  const { reviewed_against, ...authored } = detail.deployment.authored;
  return { authored, ...(detail.deployment.observed ? { observed: detail.deployment.observed } : {}),
    framework: detail.deployment.framework,
    sections: Object.fromEntries(Object.entries(detail.deployment.sections).flatMap(([section, reference]) => reference ? [[section, { total: reference.total }]] : [])),
    ...(detail.deployment.conflicts?.length ? { conflicts: detail.deployment.conflicts } : {}) };
}

function planHostFacts(detail: Detail, effective: Record<string, string | null>, includeDetails: boolean) {
  function fact(id: string, names: string[], full: string, compact?: string) {
    const target = Object.fromEntries(names.map(name => [name, effective[name] ?? null]));
    const requirement = includeDetails ? full : compact;
    return { id, target, ...(requirement !== undefined ? { requirement } : {}) };
  }
  const items = [
    fact('bridge_exists', ['var_brg'], 'Must exist and be a Linux/OVS bridge.'),
    fact('rootdir_storage', ['var_container_storage'], 'Active node storage supporting rootdir.'),
    fact('template_storage', ['var_template_storage'], 'Active node storage supporting vztmpl; fallback can change placement.', 'Fallback can change placement.'),
    fact('ctid_available', ['var_ctid'], 'ID/configs/volumes free just before install; not reserved; occupied ID may be replaced.', 'Not reserved; an occupied ID may be replaced.'),
    fact('template_available', ['var_os', 'var_version'], 'OS/version/host-architecture template usable or downloadable to template storage; record archive.'),
    fact('free_resources', ['var_cpu', 'var_ram', 'var_disk'], 'Free CPU/RAM/root disk plus template download/staging space.'),
    fact('onboot_effect', ['var_onboot'], '1 autostarts on host boot; 0 does not. Install starts CT either way.', 'Install starts the CT either way.')
  ];
  for (const requirement of detail.compatibility?.requirements ?? []) {
    if (requirement.architecture || requirement.kind === 'libc') items.push(fact(requirement.kind, [], requirement.message, requirement.message));
  }
  return { status: 'unchecked' as const, items };
}

function planDetails(detail: Detail, revision: string) {
  return {
    summary: planSummary(detail, revision),
    script_variable_names: detail.variables.filter(v => v.origin === 'script').map(v => v.name),
    compatibility: detail.compatibility ?? null,
    deployment: deploymentSummary(detail, true),
    values_semantics: 'Static inputs, not observed host config; null is unresolved.',
  };
}

export function deploymentPlan(detail: Detail, manifest: Manifest, mirror: string | undefined, values: Record<string, string>, includeDetails = false) {
  const prepared = prepareCommand(detail, manifest, mirror, values);
  const accepted = detail.variables.filter(v => !v.sensitive);
  const selected = includeDetails ? accepted : accepted.filter(v => Object.hasOwn(values, v.name));
  const effective = prepared.effective_values;
  const unresolved: Record<string, string[]> = {};
  for (const v of accepted) if (effective[v.name] === null || (['var_ctid', 'var_container_storage', 'var_template_storage'].includes(v.name) && effective[v.name] === '')) {
    const kind = effective[v.name] === '' ? 'host_derived' : v.default.kind;
    (unresolved[kind] ??= []).push(v.name);
  }
  const host_facts = planHostFacts(detail, effective, includeDetails);
  const details = includeDetails ? planDetails(detail, manifest.revision) : undefined;
  const valueRows = selected.map(v => ({ name: v.name, ...(Object.hasOwn(values, v.name) ? { requested: values[v.name] } : {}),
    effective: effective[v.name], emitted: Object.hasOwn(prepared.emitted, v.name) }));
  const names = selected.map(v => v.name);
  let count = selected.length;
  for (;;) {
    const projected = projectVariables(selected.slice(0, count), includeDetails);
    const next = count < selected.length ? { tool: 'get_script_variables', args: { type: 'lxc', slug: detail.slug,
      names, include_evidence: includeDetails, revision: manifest.revision,
      cursor: encodeCursor(manifest.revision, count, variableScope(detail.slug, 'script', names, false, includeDetails)) } } : null;
    const detailed = details && { ...details, summary: { ...details.summary } };
    const output = { ...commandProjection(prepared, includeDetails), ...detailed, values: valueRows,
      variables: { ...projected, total: selected.length, follow_up: next },
      unresolved, host_facts,
      ...(prepared.requested_selection || includeDetails ? { requested_selection: prepared.requested_selection } : {}),
      ...(prepared.effective_selection || includeDetails ? { effective_selection: prepared.effective_selection } : {}) };
    // Prose recovery is the same route as normal metadata/descriptor reads.
    const prose: ProseField[] = projected.items.flatMap(item => ['help', 'label'].map(key => ({ object: item, key, field: `${item.name}/${key}`,
      follow_up: { tool: 'get_script', args: { type: 'lxc', slug: detail.slug, revision: manifest.revision,
        field: `/variables/${detail.variables.findIndex(v => v.name === item.name)}/${key}` } } })));
    if (detailed) prose.unshift({ object: detailed.summary, key: 'title', field: 'summary/title',
      follow_up: { tool: 'get_script', args: { type: 'lxc', slug: detail.slug, revision: manifest.revision, field: '/title' } } });
    const fitted = fitProse(output, prose);
    if (resultSize(fitted) <= RESULT_BUDGET) return fitted;
    if (!count) throw new ToolError('result_too_large', 'Plan essentials exceed 24 KiB. Use fewer overrides; descriptors remain available via get_script_variables.');
    count--;
  }
}

function withoutEvidence(value: unknown): unknown {
  if (Array.isArray(value)) return value.map(withoutEvidence);
  if (value && typeof value === 'object') return Object.fromEntries(Object.entries(value).filter(([key]) => key !== 'evidence').map(([key, child]) => [key, withoutEvidence(child)]));
  return value;
}
function referencedEvidence(value: unknown, ids = new Set<string>()) {
  if (Array.isArray(value)) value.forEach(child => referencedEvidence(child, ids));
  else if (value && typeof value === 'object') for (const [key, child] of Object.entries(value)) {
    if (key === 'evidence' && Array.isArray(child)) child.forEach(id => { if (typeof id === 'string') ids.add(id); });
    else referencedEvidence(child, ids);
  }
  return ids;
}
export function sectionContents(document: SectionDocument | FrameworkDocument): { items: JsonObject[]; context: JsonObject; evidence?: SectionDocument['evidence'] } {
  if ('section' in document) {
    const { items, evidence, ...context } = document;
    return { items, context, evidence };
  }
  const { effects, helpers, ...context } = document;
  return { items: [...effects, ...Object.entries(helpers).map(([name, helper]) => ({ kind: 'helper', name, ...helper }))], context };
}
export function sectionPage(rows: JsonObject[], context: JsonObject, evidence: SectionDocument['evidence'] | undefined, includeEvidence: boolean) {
  if (!includeEvidence) return withoutEvidence({ items: rows, context }) as { items: JsonObject[]; context: JsonObject };
  const refs = referencedEvidence([rows, context]);
  return { items: rows, context, ...(evidence ? { evidence: Object.fromEntries(Object.entries(evidence).filter(([id]) => refs.has(id))) } : {}) };
}
