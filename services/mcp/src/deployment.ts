import { ToolError, type Detail, type FrameworkDocument, type JsonObject, type Manifest, type SectionDocument } from './data';
import { prepareCommand, commandProjection } from './command';
import { projectCompatibility, projectVariables } from './projection';
import { encodeCursor, summary } from './catalogue';
import { resultSize, RESULT_BUDGET } from './results';
import { excerpt, fitProse } from './prose';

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

export function deploymentPlan(detail: Detail, manifest: Manifest, mirror: string | undefined, values: Record<string, string>, includeDetails = false) {
  const prepared = prepareCommand(detail, manifest, mirror, values);
  const accepted = detail.variables.filter(v => !v.sensitive);
  const supplied = accepted.filter(v => Object.hasOwn(values, v.name));
  const selected = includeDetails ? accepted : supplied;
  const effective = prepared.effective_values;
  const visible = includeDetails ? accepted : supplied;
  const unresolved: Record<string, string[]> = {};
  for (const v of accepted) if (effective[v.name] === null || (['var_ctid', 'var_container_storage', 'var_template_storage'].includes(v.name) && effective[v.name] === '')) {
    const kind = effective[v.name] === '' ? 'host_derived' : v.default.kind;
    (unresolved[kind] ??= []).push(v.name);
  }
  const target = (names: string[]) => Object.fromEntries(names.map(name => [name, effective[name] ?? null]));
  const fact = (id: string, names: string[], requirement: string) => ({ id, target: target(names), requirement });
  const hostFacts = [
    fact('bridge_exists', ['var_brg'], 'Must exist and be a Linux/OVS bridge.'),
    fact('rootdir_storage', ['var_container_storage'], 'Active node storage supporting rootdir.'),
    fact('template_storage', ['var_template_storage'], 'Active node storage supporting vztmpl; fallback can change placement.'),
    fact('ctid_available', ['var_ctid'], 'ID/configs/volumes free just before install; not reserved; occupied ID may be replaced.'),
    fact('template_available', ['var_os', 'var_version'], 'OS/version/host-architecture template usable or downloadable to template storage; record archive.'),
    fact('free_resources', ['var_cpu', 'var_ram', 'var_disk'], 'Free CPU/RAM/root disk plus template download/staging space.'),
    fact('onboot_effect', ['var_onboot'], '1 autostarts on host boot; 0 does not. Install starts CT either way.')
  ];
  for (const requirement of detail.compatibility?.requirements ?? []) {
    if (requirement.architecture || requirement.kind === 'libc') hostFacts.push(fact(requirement.kind, [], requirement.message));
  }
  let count = selected.length;
  for (;;) {
    const projected = projectVariables(selected.slice(0, count), includeDetails);
    const names = selected.map(v => v.name);
    const next = count < selected.length ? { tool: 'get_script_variables', args: { type: 'lxc', slug: detail.slug,
      names, include_evidence: includeDetails, revision: manifest.revision,
      cursor: encodeCursor(manifest.revision, count, variableScope(detail.slug, 'script', names, false, includeDetails)) } } : null;
    const { id, tags, ...scriptSummary } = summary(detail, manifest.revision);
    if (!includeDetails) {
      scriptSummary.snippet = excerpt(detail.description, 100);
      if (scriptSummary.snippet !== detail.description && !scriptSummary.truncated) scriptSummary.truncated = [{ field: 'snippet',
        follow_up: { tool: 'get_script', args: { type: 'lxc', slug: detail.slug, revision: manifest.revision } } }];
    }
    const output = { ...commandProjection(prepared, includeDetails), summary: scriptSummary,
      values_semantics: 'Static inputs, not observed host config; null is unresolved.',
      values: visible.map(v => ({ name: v.name, ...(Object.hasOwn(values, v.name) ? { requested: values[v.name] } : {}),
        effective: effective[v.name], emitted: Object.hasOwn(prepared.emitted, v.name) })),
      script_variable_names: detail.variables.filter(v => v.origin === 'script').map(v => v.name),
      variables: { ...projected, total: selected.length, follow_up: next },
      compatibility: projectCompatibility(detail.compatibility, includeDetails) ?? null,
      deployment: deploymentSummary(detail, includeDetails), unresolved, host_facts: { status: 'unchecked', items: hostFacts },
      ...(prepared.requested_selection || includeDetails ? { requested_selection: prepared.requested_selection } : {}),
      ...(prepared.effective_selection || includeDetails ? { effective_selection: prepared.effective_selection } : {}) };
    // Prose recovery is the same route as normal metadata/descriptor reads.
    const prose = projected.items.flatMap(item => ['help', 'label'].map(key => ({ object: item, key, field: `${item.name}/${key}`,
      follow_up: { tool: 'get_script', args: { type: 'lxc', slug: detail.slug, revision: manifest.revision,
        field: `/variables/${detail.variables.findIndex(v => v.name === item.name)}/${key}` } } })));
    const fitted = fitProse(output, [{ object: output.summary, key: 'title', field: 'summary/title',
      follow_up: { tool: 'get_script', args: { type: 'lxc', slug: detail.slug, revision: manifest.revision, field: '/title' } } }, ...prose]);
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
