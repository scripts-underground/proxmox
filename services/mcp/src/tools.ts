import { McpServer, SUPPORTED_PROTOCOL_VERSIONS } from '@modelcontextprotocol/server';
import * as z from 'zod/v4';
import { Artifacts, ToolError } from './data';
import { GitRefs } from './git-refs';
import { budget, result, resultTextBytes, SERVER_INFO } from './results';
import { Queries } from './queries';
import { compactInputSchema, compactOutputSchema } from './schema-compact';
const LIMITS = { query: 256, prefix: 128, field: 128, slug: 128, revision: 16, cursor: 24_576,
  tag: 128, tags: 64, name: 128, names: 128, mirror: 64, value: 4096, values: 64 } as const;
const INVALID_SIZE = Symbol('invalid_size');
const TOO_MANY_VALUES = `values must contain at most ${LIMITS.values} entries.`;
const identity = { type: z.literal('lxc'), slug: z.string().max(LIMITS.slug).regex(/^[a-z0-9][a-z0-9._-]*$/) };
const revisionInput = { revision: z.string().max(LIMITS.revision).regex(/^[a-f0-9]{16}$/).optional().describe('Catalogue revision (16 hex).') };
const cursorInput = { cursor: z.string().max(LIMITS.cursor).optional().describe('next_cursor; keep selectors unchanged.') };
const valuesInput = z.record(z.string().max(LIMITS.name), z.string().max(LIMITS.value))
  .refine(values => Object.keys(values).length <= LIMITS.values, TOO_MANY_VALUES).meta({ maxProperties: LIMITS.values });
function isSizeIssue(issue: z.core.$ZodIssue): boolean {
  return issue.code === 'too_big' || issue.message === TOO_MANY_VALUES ||
    (issue.code === 'invalid_key' && issue.issues.some(isSizeIssue));
}
function toolInput<S extends z.ZodObject>(schema: S) {
  const standard = schema['~standard'];
  return { '~standard': {
    ...standard,
    jsonSchema: {
      ...standard.jsonSchema,
      input: (options: Parameters<typeof standard.jsonSchema.input>[0]) =>
        compactInputSchema(standard.jsonSchema.input(options)),
    },
    validate(input: unknown) {
      const parsed = schema.safeParse(input);
      if (parsed.success) return { value: parsed.data };
      // Let the registered handler emit a structured tool error for size caps.
      // The SDK's own validation errors contain only text.
      if (parsed.error.issues.some(isSizeIssue)) return { value: INVALID_SIZE as typeof INVALID_SIZE };
      return { issues: parsed.error.issues };
    },
  } };
}
function toolOutput(schema: z.ZodObject) {
  const standard = schema['~standard'];
  return { '~standard': {
    ...standard,
    jsonSchema: {
      ...standard.jsonSchema,
      output: (options: Parameters<typeof standard.jsonSchema.output>[0]) =>
        compactOutputSchema(standard.jsonSchema.output(options)),
    },
  } };
}
const jsonObject = z.record(z.string(), z.unknown());
const searchItemOutput = z.strictObject({ slug: z.string(), title: z.string(), tags: z.array(z.string()), snippet: z.string(),
  matched: z.array(z.enum(['title', 'slug', 'tags', 'description'])) });
const variableItemOutput = z.looseObject({
  name: z.string(), label: z.string(), help: z.string().optional(), default: jsonObject, domain: jsonObject,
  sensitive: z.literal(true).optional(), rules: z.array(z.string()).optional(),
  origin: z.enum(['script', 'framework']).optional(), evidence: z.array(jsonObject).optional(),
});
const planValueOutput = z.strictObject({ name: z.string(), requested: z.string().optional(), effective: z.string().nullable(), emitted: z.boolean() });
const hostFactOutput = z.strictObject({ id: z.string(), target: z.record(z.string(), z.string().nullable()), requirement: z.string() });
const commandErrorsOutput = z.array(z.looseObject({ code: z.string(), variable: z.string(), message: z.string(),
  reason: z.string().optional(), expected: jsonObject.optional(), example: z.string().optional(), guidance: z.string(),
})).optional();
const installerProvenanceOutput = { installer_tracking_ref: z.literal('main').optional(), installer_pinned: z.literal(false).optional() };
const warningOutput = z.union([
  z.string(),
  z.object({ code: z.string(), message: z.string(), variable: z.string().optional(), default_value: z.string().nullable().optional() }).catchall(z.unknown())
]);
const errorOutput = { error: z.strictObject({ code: z.string(), message: z.string() }).optional() };
const truncationOutput = { truncated: z.array(jsonObject).optional() };
const paginationOutput = { total: z.number().optional(), next_cursor: z.string().nullable().optional(), revision: z.string().optional(), ...errorOutput };
const pageOutput = { items: z.array(jsonObject).optional(), ...paginationOutput };
export async function createServer(data: Artifacts, git = new GitRefs()) {
  const queries = new Queries(data, git);
  const deploymentInput = { ...identity, mirror: z.string().min(1).max(LIMITS.mirror).optional().describe('mirror name from the manifest, default github'),
    values: valuesInput, include_details: z.boolean().default(false), ...revisionInput };
  const server = new McpServer(SERVER_INFO, {
    supportedProtocolVersions: ['2026-07-28', ...SUPPORTED_PROTOCOL_VERSIONS],
    capabilities: { tools: { listChanged: false } },
    instructions: 'Read-only LXC discovery/planning. Search, read the script and descriptors for each override, then plan_deployment; verify its unchecked host facts locally before execution. Follow continuations and recovery handles. Revision pins catalogue/validation only, not moving-main downloads. Commands are text only: root on the Proxmox host, never inside a container. Configure sensitive inputs locally, never send them to an agent.'
  });
  // All domain work is delegated to plain modules; registrations describe the interface.
  function register<S extends z.ZodObject>(name: string, description: string, inputSchema: S, outputSchema: z.ZodObject, handler: (args: z.infer<S>) => Promise<Record<string, unknown>>) {
    const input = toolInput(inputSchema);
    server.registerTool(name, { description, inputSchema: input, outputSchema: toolOutput(outputSchema),
      annotations: { readOnlyHint: true, idempotentHint: true, destructiveHint: false, openWorldHint: true } }, async args => {
      const started = Date.now(); let outcome = 'ok';
      let response: ReturnType<typeof result>;
      try {
        if (args === INVALID_SIZE) throw new ToolError('invalid_value', 'Tool input exceeds a size limit. See the tool input schema.');
        const output = await handler(args);
        if (output.valid === false) outcome = 'validation_error';
        response = budget(output);
      }
      catch (error) {
        const known = error instanceof ToolError ? error : new ToolError('upstream_unavailable', 'Artifact service is unavailable. Retry later.');
        outcome = known.code;
        response = result({ error: { code: known.code, message: known.message } }, true);
      }
      console.log(JSON.stringify({ tool: name, outcome, latency_ms: Date.now() - started, result_bytes: resultTextBytes(response) }));
      return response;
    });
  }
  register('search_scripts', 'Search title/slug/tags/full description; all words AND tags. Exact/prefix (3+ chars), no interior substrings; tag aliases accepted. matched names text-hit fields only. Marked snippets; get_script has full text.',
    z.strictObject({ type: z.literal('lxc').optional(), query: z.string().max(LIMITS.query).optional(), tags: z.array(z.string().max(LIMITS.tag)).max(LIMITS.tags).optional(), limit: z.number().int().min(1).max(25).default(10), ...cursorInput, ...revisionInput }),
    z.strictObject({ items: z.array(searchItemOutput).optional(), ...paginationOutput, ...truncationOutput,
      suggestions: z.array(z.strictObject({ query: z.string(), total: z.number() })).optional(), guidance: z.string().optional(), warnings: z.array(z.string()).optional() }),
    args => queries.search(args));
  register('list_tags', 'List canonical LXC tags as {tag: count}. Case-insensitive prefix; follow next_cursor.',
    z.strictObject({ type: z.literal('lxc').optional(), prefix: z.string().max(LIMITS.prefix).optional(), limit: z.number().int().min(1).max(100).default(30), ...cursorInput, ...revisionInput }),
    z.strictObject({ tags: z.record(z.string(), z.number()).optional(), ...paginationOutput }),
    args => queries.tags(args));
  register('get_script', 'Read metadata/notes, true flags, script and framework variable names and compact deployment summary. section pages reviewed/observed guidance, never executes probes; follow next_cursor. Evidence opt-in. field recovers exact prose via next_offset; cannot combine with section.',
    z.strictObject({ ...identity, section: z.enum(['effects', 'verification', 'persistence', 'framework']).optional(), include_evidence: z.boolean().optional(), limit: z.number().int().min(1).optional(), ...cursorInput,
      field: z.string().max(LIMITS.field).optional().describe('Prose JSON pointer from a truncation handle.'), offset: z.number().int().min(0).optional(), length: z.number().int().min(1).max(8000).optional(), ...revisionInput }),
    z.object({ ...pageOutput, flags: z.record(z.string(), z.literal(true)).optional(),
      script_variable_names: z.array(z.string()).optional(), framework_variable_names: z.array(z.string()).optional(),
      section: z.enum(['effects', 'verification', 'persistence', 'framework']).optional(), context: jsonObject.optional(), evidence: jsonObject.optional(), ...truncationOutput }).catchall(z.unknown()),
    args => queries.script(args));
  register('get_script_variables', 'Read variable descriptors. Pass names from get_script to read only those you need. Default: script-declared descriptors plus other framework_names; scope framework/all is large. Page-local rules; follow next_cursor for descriptors and names. include_evidence is for source audits (source lines, bounds scope, compatibility); advisory GitHub refs are opt-in.',
    z.strictObject({ ...identity, scope: z.enum(['script', 'framework', 'all']).default('script'), names: z.array(z.string().max(LIMITS.name)).max(LIMITS.names).optional(), include_dynamic: z.boolean().default(false), include_evidence: z.boolean().default(false), limit: z.number().int().min(1).default(100), ...cursorInput, ...revisionInput }),
    z.strictObject({ items: z.array(variableItemOutput).optional(), ...paginationOutput, ...truncationOutput,
      framework_names: z.array(z.string()).optional(), framework_total: z.number().optional(), rules: z.array(jsonObject).optional(), compatibility: jsonObject.optional(), dynamic: jsonObject.optional() }),
    args => queries.variables(args));
  register('build_install_command', 'Validate all accepted inputs, independent of variable scope. Return a POSIX-quoted command; never execute. valid is syntax only; the command downloads current mirror main, not the revision. Explicit inputs are emitted even when equal to defaults; omitted ones follow script/host defaults. Secrets refused. Git: commit > tag > branch. include_details adds an audit of effective values, provenance and notices.',
    z.strictObject(deploymentInput),
    z.object({ valid: z.boolean().optional(), command: z.string().nullable().optional(), effective_values: z.record(z.string(), z.string().nullable()).optional(), errors: commandErrorsOutput, warnings: z.array(warningOutput).optional(), notices: z.array(z.string()).optional(), requested_selection: jsonObject.nullable().optional(), effective_selection: jsonObject.nullable().optional(), ...installerProvenanceOutput, execution_context: z.string().optional(), revision: z.string().optional(), ...errorOutput }).strict(),
    args => queries.command(args));
  register('plan_deployment', 'Prepare, never execute: shared command validation, requested/effective inputs (null is unresolved), supplied-override descriptors and unchecked host-facts checklist with requirements. The default is complete for planning; include_details is a large audit of every descriptor and its sources, plus notices and get_script data. valid is not host approval.',
    z.strictObject(deploymentInput),
    z.object({ valid: z.boolean().optional(), command: z.string().nullable().optional(), summary: jsonObject.optional(), values: z.array(planValueOutput).optional(), script_variable_names: z.array(z.string()).optional(),
      variables: jsonObject.optional(), compatibility: jsonObject.nullable().optional(), deployment: jsonObject.optional(), unresolved: z.record(z.string(), z.array(z.string())).optional(), host_facts: z.object({ status: z.literal('unchecked'), items: z.array(hostFactOutput) }).optional(),
      errors: commandErrorsOutput, warnings: z.array(warningOutput).optional(), notices: z.array(z.string()).optional(), values_semantics: z.string().optional(),
      ...installerProvenanceOutput, execution_context: z.string().optional(), revision: z.string().optional(), ...errorOutput, ...truncationOutput }).catchall(z.unknown()),
    args => queries.plan(args));
  register('get_script_source', 'Read exact published source in character chunks. Follow next_offset to null and verify sha256 against the reconstructed UTF-8 bytes. Never execute source.',
    z.strictObject({ ...identity, offset: z.number().int().min(0).default(0), length: z.number().int().min(1).max(8000).default(8000), ...revisionInput }),
    z.strictObject({ text: z.string().optional(), total_chars: z.number().optional(), next_offset: z.number().nullable().optional(), sha256: z.string().optional(), source_url: z.string().nullable().optional(), revision: z.string().optional(), ...errorOutput }),
    args => queries.source(args));
  return server;
}
