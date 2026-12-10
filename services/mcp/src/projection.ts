import type { Compatibility, Descriptor } from './data';

// Shared descriptor/rule projection for variable pages and deployment plans.
export function projectVariables(variables: Descriptor[], includeEvidence = false) {
  const rules: NonNullable<Descriptor['rules']> = [];
  const items = variables.map(v => {
    const references = (v.rules ?? []).map(rule => {
      let i = rules.findIndex(r => JSON.stringify(r) === JSON.stringify(rule));
      if (i < 0) { i = rules.length; rules.push(rule); }
      return `rule-${i + 1}`;
    });
    return { name: v.name, label: v.label, ...(v.help !== null ? { help: v.help } : {}),
      default: { ...v.default, ...(!v.default.operator ? { empty_semantics: v.empty_semantics } : {}) }, domain: v.domain,
      ...(v.sensitive ? { sensitive: true } : {}), ...(references.length ? { rules: references } : {}),
      ...(includeEvidence ? { origin: v.origin, evidence: v.evidence } : {}) };
  });
  return { items, rules: rules.map((rule, i) => ({ id: `rule-${i + 1}`, ...rule })) };
}
export function projectCompatibility(facts?: Compatibility, includeEvidence = false) {
  if (!facts || includeEvidence) return facts;
  return { declared_target: facts.declared_target,
    package_managers: [...new Map(facts.package_managers.map(({ evidence, ...fact }) => [JSON.stringify(fact), fact])).values()],
    requirements: facts.requirements.map(({ evidence, ...requirement }) => requirement) };
}
