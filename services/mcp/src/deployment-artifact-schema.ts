import { z } from 'zod';

// Trusted read-side contracts for the deployment payloads. The authoring
// constraints and evidence crosschecks remain with the generator.
const text = z.string();
const strings = z.array(text);
const digest = text.regex(/^[a-f0-9]{64}$/);
const version = z.literal(1);
const status = z.enum(['not_authored', 'current', 'needs_review']);
const point = z.object({ file: text, line: z.int().positive() });
const range = z.object({ file: text, start_line: z.int().positive(), end_line: z.int().positive(), sha256: digest.optional() });
const reference = range.extend({ review_status: z.enum(['current', 'needs_review', 'pinned_source_review_only']),
  repository: text.optional(), repo: text.optional(), commit: text.regex(/^[a-f0-9]{40}$/).optional(), url: text.optional() });
const phase = z.enum(['install', 'update', 'uninstall', 'unknown']);
const context = z.enum(['host', 'guest', 'unknown']);
const manager = z.enum(['systemd', 'openrc']);
const runtime = z.object({ name: text, version_policy: z.enum(['release_source_pin', 'explicit', 'project_requirement', 'moving', 'unknown']),
  reviewed_version: text.optional(), used_for: z.array(z.enum(['build', 'runtime'])).min(1) });
const commit = text.regex(/^[a-f0-9]{40}$/);
const upstream = z.object({ repo: text, commit, version: text.optional() });
const reviewed = z.object({ installer_commit: commit, application: upstream.optional(),
  upstreams: z.array(upstream.extend({ name: text, tag: text.optional() })).min(1).optional() });

const sectionNames = ['effects', 'verification', 'persistence'] as const;
export type DeploymentSection = typeof sectionNames[number] | 'framework';
export type JsonObject = Record<string, unknown>;
export const frameworkPath = 'framework/lxc.json';
export function deploymentPath(slug: string, section: Exclude<DeploymentSection, 'framework'>) {
  return `deployment/lxc/${slug}/${section}.json`;
}

const sectionRef = z.object({ artifact_path: text, total: z.int().nonnegative() });
export const deploymentSummarySchema = z.object({
  authored: z.object({ status, reviewed_against: reviewed.optional(), runtimes: z.array(runtime).optional(), warnings: strings.optional() }),
  observed: z.object({ status: z.literal('partial'), counts: z.record(text, z.int().positive()) }),
  framework: z.object({ artifact_path: z.literal(frameworkPath) }),
  sections: z.strictObject({ effects: sectionRef, verification: sectionRef.optional(), persistence: sectionRef.optional() }),
  conflicts: strings,
});
export function hasDeploymentIdentity(slug: string, deployment: z.infer<typeof deploymentSummarySchema>) {
  return sectionNames.every(section => !deployment.sections[section] ||
    deployment.sections[section].artifact_path === deploymentPath(slug, section));
}

const common = { id: text, origin: z.literal('authored'), evidence: strings.min(1) };
const effect = z.strictObject({ ...common, kind: z.enum(['runtime', 'build', 'install', 'update', 'uninstall']), context, phase,
  hook: text, condition: text, summary: text, runtime: runtime.optional() });
const argument = z.object({ kind: z.enum(['literal', 'symbolic']), value: text, opaque: z.literal(true).optional() });
const observed = z.strictObject({ id: text, origin: z.literal('observed'),
  kind: z.enum(['runtime_helper_call', 'package_command', 'service_definition', 'user_command']), context, phase,
  hook: text.nullable(), enclosing_function: text.nullable(), condition: z.literal('unknown'),
  command: text.optional(), args: z.array(argument), helper_ref: text.optional(), inputs: z.record(text, argument).optional(),
  manager: manager.optional(), name: text.optional(), path: argument.optional(), user: argument.optional(),
  evidence_precision: z.enum(['heredoc', 'script_inventory']).optional(), evidence: z.array(range.required({ sha256: true })).min(1) });
const env = text.regex(/^[A-Z][A-Z0-9_]*$/);
const listener = z.object({ id: text, evidence: common.evidence, protocol: z.enum(['http', 'https', 'tcp', 'udp']), primary: z.boolean(),
  bind_default: text, port_default: z.int().min(1).max(65535), condition: text,
  configuration: z.object({ file: text, host_key: env.optional(), port_key: env.optional(), prefix_key: env.optional() }).optional() });
const probe = { ...common, context: z.literal('guest'), intent: z.literal('read_only'), condition: text.optional() };
const pointer = text.regex(/^(\/([^~]|~[01])*)*$/);
const predicate = z.discriminatedUnion('op', [
  z.object({ op: z.literal('equals_expected'), pointer, expected_from: z.enum(['selected_release.version', 'selected_release.commit']) }),
  z.object({ op: z.literal('type'), pointer, value: z.enum(['boolean', 'string', 'number', 'null']) }),
  z.object({ op: z.literal('equals'), pointer, value: z.union([text, z.number(), z.boolean(), z.null()]) }),
]);
const verification = z.discriminatedUnion('kind', [
  z.strictObject({ ...probe, kind: z.literal('service_status'), manager, unit: text,
    expected: z.object({ active: z.enum(['active', 'inactive']), enabled: z.enum(['enabled', 'disabled']).optional() }) }),
  z.strictObject({ ...probe, kind: z.literal('http_get'), method: z.literal('GET'), listener: text, path: text, path_prefix_from: env.optional(),
    authentication: z.literal('not_required'), expected_status: z.int().min(100).max(599), json: z.array(predicate).optional() }),
]);
const persistence = z.strictObject({ ...common, path: z.object({ default: text, override_env: env.optional(), install_input: text.optional(),
  fallback_root: text.optional(), fallback_relative: text.optional() }),
  role: z.enum(['essential', 'rebuildable_with_caveat', 'release_artifacts', 'installer_bookkeeping', 'temporary']), sensitive: z.boolean().optional(),
  backup: z.enum(['required', 'operator_choice', 'deployment_recovery', 'not_required']), contents: text });

const sectionBase = { schema_version: version, authored_status: status, evidence: z.record(text, z.array(reference).min(1)),
  notes_ref: text.optional(), unknowns: strings.optional() };
const coverage = z.object({ status: z.literal('partial'), opacity: strings });
const sectionCoverage = coverage.extend({ basis: text, kinds: strings, unexpanded_helpers: strings });
export const deploymentSectionSchemas = {
  effects: z.strictObject({ ...sectionBase, section: z.literal('effects'), items: z.array(z.union([effect, observed])), coverage: sectionCoverage,
    listeners: z.array(listener).optional(), reviewed_against: reviewed.optional() }),
  verification: z.strictObject({ ...sectionBase, section: z.literal('verification'), items: z.array(verification), coverage: sectionCoverage.optional(),
    first_run: z.object({ condition: text, setup_required: z.boolean(), default_password: z.literal('not_provisioned'), action: text, evidence: strings }).optional() }),
  persistence: z.strictObject({ ...sectionBase, section: z.literal('persistence'), items: z.array(persistence), coverage: sectionCoverage.optional(),
    backup: z.object({ include: strings, consistency: text, additional: text, evidence: strings }).optional(),
    cleanup: z.object({ automatic: z.literal(false), preserve: strings, guidance: text, evidence: strings }).optional() }),
};
export const frameworkSchema = z.strictObject({ schema_version: version, type: z.literal('lxc'),
  execution_context: z.literal('run as root on the Proxmox host'), coverage, install_sequence: strings.min(1),
  effects: z.array(z.object({ id: text, context: z.enum(['host', 'guest']), phase: z.literal('install'),
    condition: text, summary: text, evidence: z.array(point).min(1) })),
  helpers: z.record(text, z.object({ summary: text, inputs: strings, evidence: z.array(point).min(1) })),
  source_hashes: z.record(text, digest), review_status: z.enum(['current', 'needs_review']),
  onboot: z.object({ option_expression: text, summary: text, input: z.literal('var_onboot').optional(), default: z.literal('1').optional(), evidence: z.array(point) }),
});
export type FrameworkDocument = z.infer<typeof frameworkSchema>;
export type SectionDocument = z.infer<typeof deploymentSectionSchemas[keyof typeof deploymentSectionSchemas]>;
