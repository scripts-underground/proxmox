import publication from '../../../tools/agent/contract/publication.json';

type Publication = typeof publication;

// The contract lists these templates in artifact-role order.
export const [indexPath, tagsPath, frameworkPath] = publication.required;
const [scriptTemplate, sourceTemplate] = publication.per_script_required;
export const slugPattern = new RegExp(publication.slug_pattern);

function withSlug(template: string, slug: string) {
  return template.replace('{slug}', () => slug);
}

export function scriptPath(slug: string) { return withSlug(scriptTemplate, slug); }
export function sourcePath(slug: string) { return withSlug(sourceTemplate, slug); }
export function deploymentPath(slug: string, section: string) {
  return withSlug(publication.section_path.replace('{section}', section), slug);
}

function scriptTemplates(contract: Publication, sections: readonly string[]) {
  return [...contract.per_script_required, ...contract.per_script_optional_sections
    .filter(section => sections.includes(section))
    .map(section => contract.section_path.replace('{section}', section))];
}

export function expectedPaths(contract: Publication, slugs: readonly string[], sectionsBySlug: Record<string, string[]>) {
  const paths = new Set([...contract.required, ...contract.schemas.map(name => contract.schema_path.replace('{name}', name))]);
  for (const slug of slugs) {
    for (const template of scriptTemplates(contract, sectionsBySlug[slug] ?? [])) paths.add(withSlug(template, slug));
  }
  return paths;
}

function escapeRegex(text: string) { return text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'); }

function knownPathMatcher(contract: Publication) {
  const slug = contract.slug_pattern.replace(/^\^|\$$/g, '');
  const scripts = scriptTemplates(contract, contract.per_script_optional_sections)
    .map(template => template.split('{slug}').map(escapeRegex).join(`(?:${slug})`));
  const fixed = [...expectedPaths(contract, [], {})].map(escapeRegex);
  return new RegExp(`^(?:${[...fixed, ...scripts].join('|')})$`);
}

export const knownRevisionPath = knownPathMatcher(publication);
