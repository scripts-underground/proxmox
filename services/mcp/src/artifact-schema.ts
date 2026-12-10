import { z } from 'zod';
import { deploymentSummarySchema, hasDeploymentIdentity } from './deployment-artifact-schema';

// Trusted consumer schemas. Never load validation rules from the same upstream
// that supplies the data. Exported wire types are inferred from these guards.
const text = z.string();
const slug = text.regex(/^[a-z0-9][a-z0-9._-]*$/);
const version = z.literal(1);
const digest = text.regex(/^[a-f0-9]{64}$/);
const count = z.int().nonnegative();
const evidence = z.array(z.object({ file: text, line: z.int().positive() }));
const bound = z.union([z.int(), text.regex(/^-?[0-9]+$/)]);
const domain = z.object({
  kind: z.enum(['enum', 'integer', 'string', 'git_ref', 'git_repo', 'commit']),
  values: z.array(text).min(1).optional(), min: bound.optional(), max: bound.optional(),
  pattern: text.refine(isRegex).optional(), suggestions: z.array(text).optional(),
  allow_empty: z.boolean().optional(), max_length: z.int().positive().optional(),
  format: z.enum(['ipv4', 'ipv4_network', 'absolute_path', 'canonical_absolute_path', 'named_source_list']).optional(), unit: text.optional(),
  bounds_scope: z.object({ min: text.optional(), max: text.optional() }).optional(), example: text.optional(),
}).refine(value => value.kind !== 'enum' || value.values !== undefined);

function isRegex(value: string) {
  try { new RegExp(value); return true; } catch { return false; }
}

const descriptor = z.object({
  name: text.regex(/^var_[a-z0-9_]+$/), origin: z.enum(['script', 'framework']),
  label: text, help: text.nullable(), sensitive: z.boolean(),
  default: z.object({ kind: z.enum(['literal', 'expression', 'host_derived', 'none']),
    value: text.optional(), operator: z.enum([':-', '-']).optional(),
  }).refine(value => !['literal', 'expression'].includes(value.kind) || value.value !== undefined),
  empty_semantics: z.enum(['uses_default', 'empty_allowed']), domain, evidence: evidence.min(1),
  rules: z.array(z.object({ kind: text, message: text, variables: z.array(text).optional() })).optional(),
});
const compatibility = z.object({
  declared_target: z.object({ os: text, version: text }),
  package_managers: z.array(z.object({ manager: text, command: text, hook: text, evidence })),
  requirements: z.array(z.object({ kind: text, message: text, os: text.optional(), version: text.optional(),
    excluded_os: z.array(text).optional(), architecture: text.optional(), evidence })),
});
const entry = z.object({
  id: text, type: z.literal('lxc'), slug, title: text, description: text, tags: z.array(text),
  cpu: z.int().nullable(), ram: z.int().nullable(), disk: z.int().nullable(),
  port: z.union([z.int(), text]).nullable(), flags: z.record(text, z.boolean()), url: text,
});
function hasEntryIdentity(item: z.infer<typeof entry>) { return item.id === `lxc/${item.slug}`; }

const detail = entry.extend({
  schema_version: version, notes_markdown: text, links: z.object({ repo: text.nullable(), site: text.nullable() }),
  execution_context: z.literal('run as root on the Proxmox host'), variables: z.array(descriptor),
  source: z.object({ path: text, artifact_path: text, sha256: digest }), compatibility: compatibility.optional(),
  deployment: deploymentSummarySchema.optional(),
}).refine(item => hasEntryIdentity(item) && item.source.path === `scripts/lxc/${item.slug}.sh` &&
  item.source.artifact_path === `source/lxc/${item.slug}.sh` && (!item.deployment || hasDeploymentIdentity(item.slug, item.deployment)));

function isHttpBase(value: string) {
  if (!/^https?:\/\/[a-z0-9.[\]:_-]+(?:\/[a-z0-9._~/%-]*)?$/i.test(value)) return false;
  try { return Boolean(new URL(value).hostname); } catch { return false; }
}

function isSiteUrl(value: string) {
  // Require a literal authority and reject even empty query/fragment markers.
  // Let WHATWG URL validate the host and port without restricting path punctuation.
  if (!/^https?:\/\/[^/?#@\\\s]+(?=\/|$)/i.test(value) || /[?#\\\s\x00-\x1f\x7f]/.test(value)) return false;
  try { return Boolean(new URL(value).hostname); } catch { return false; }
}

function hasSafeInventory(value: { revision: string; artifacts: { path: string }[] }) {
  // Old builds listed public schema aliases; new builds list revisioned schemas.
  const paths = new Set<string>();
  const prefix = `agent/v1/${value.revision}/`;
  const known = /^(?:index\.json|tags\.json|scripts\/lxc\/[a-z0-9][a-z0-9._-]*\.json|source\/lxc\/[a-z0-9][a-z0-9._-]*\.sh|framework\/lxc\.json|deployment\/lxc\/[a-z0-9][a-z0-9._-]*\/(?:effects|verification|persistence)\.json|schema\/(?:manifest|index|tags|script|deployment-authored|deployment-section|framework-lxc)\.json)$/;
  for (const { path } of value.artifacts) {
    if (paths.has(path) || !((path.startsWith(prefix) && known.test(path.slice(prefix.length))) ||
      /^agent\/v1\/schema\/(?:manifest|index|tags|script)\.json$/.test(path))) return false;
    paths.add(path);
  }
  return true;
}

export const manifestSchema = z.object({
  schema_version: version, revision: text.regex(/^[a-f0-9]{16}$/), generated_at: z.iso.datetime(),
  counts: z.object({ scripts: count, lxc: count, tags: count }),
  artifacts: z.array(z.object({ path: text, sha256: digest })),
  mirrors: z.record(text, z.object({ url: text.refine(isHttpBase) })), site_url: text.refine(isSiteUrl).nullish(),
}).refine(hasSafeInventory);

export const artifactSchemas = {
  index: z.object({ schema_version: version, scripts: z.array(entry.refine(hasEntryIdentity)),
    tag_aliases: z.record(text, z.union([text, z.array(text)])).optional() }),
  tags: z.record(text, z.int().positive()),
  detail,
};

export type Domain = z.infer<typeof domain>;
export type Evidence = z.infer<typeof evidence>[number];
export type Compatibility = z.infer<typeof compatibility>;
export type Descriptor = z.infer<typeof descriptor>;
export type Entry = z.infer<typeof entry>;
export type Detail = z.infer<typeof detail>;
export type Manifest = z.infer<typeof manifestSchema>;
