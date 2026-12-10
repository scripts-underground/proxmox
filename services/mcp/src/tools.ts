import { McpServer, SUPPORTED_PROTOCOL_VERSIONS, type ToolCallback } from '@modelcontextprotocol/server';
import * as z from 'zod/v4';
import { Artifacts, ToolError } from './data';
import { GitRefs } from './git-refs';
import { budget, result, SERVER_INFO } from './results';
import { Queries } from './queries';
const identity = { type: z.literal('lxc'), slug: z.string().regex(/^[a-z0-9][a-z0-9._-]*$/) };
const revisionInput = { revision: z.string().regex(/^[a-f0-9]{16}$/).optional().describe('Catalogue revision (16 hex).') };
const cursorInput = { cursor: z.string().optional().describe('next_cursor; keep selectors unchanged.') };
const jsonObject = z.record(z.string(), z.unknown());
const warningOutput = z.union([
  z.string(),
  z.object({ code: z.string(), message: z.string(), variable: z.string().optional(), default_value: z.string().nullable().optional() }).catchall(z.unknown())
]);
const errorOutput = { error: z.strictObject({ code: z.string(), message: z.string() }).optional() };
const truncationOutput = { truncated: z.array(jsonObject).optional() };
const pageOutput = { items: z.array(jsonObject).optional(), total: z.number().optional(), next_cursor: z.string().nullable().optional(), revision: z.string().optional(), ...errorOutput };
const MIRROR_DISCOVERY_TIMEOUT_MS = 1000;
async function mirrorInput(data: Artifacts) {
  try {
    const mirrors = Object.keys((await data.manifest(MIRROR_DISCOVERY_TIMEOUT_MS)).mirrors).sort();
    if (mirrors.length) return z.enum(mirrors as [string, ...string[]]);
  } catch (error) {
    if (!(error instanceof ToolError) || error.code !== 'upstream_unavailable') throw error;
  }
  // Discovery stays available. Command preparation still checks the mirror
  // against a validated manifest before returning any install command.
  return z.string().describe('Mirror choices unavailable; retry after the artifact manifest is available.');
}
export async function createServer(data: Artifacts, git = new GitRefs()) {
  const queries = new Queries(data, git);
  const deploymentInput = { ...identity, mirror: await mirrorInput(data), values: z.record(z.string(), z.string()), include_details: z.boolean().default(false), ...revisionInput };
  const server = new McpServer(SERVER_INFO, {
    supportedProtocolVersions: ['2026-07-28', ...SUPPORTED_PROTOCOL_VERSIONS],
    capabilities: { tools: { listChanged: false } },
    instructions: 'Read-only LXC discovery/planning. Search, read the script and descriptors for each override, then plan_deployment; verify its unchecked host facts locally before execution. Follow continuations and recovery handles. Revision pins catalogue/validation only, not moving-main downloads. Commands are text only: root on the Proxmox host, never inside a container. Configure sensitive inputs locally, never send them to an agent.'
  });
  // All domain work is delegated to plain modules; registrations describe the interface.
  function register<S extends z.ZodObject>(name: string, description: string, inputSchema: S, outputSchema: z.ZodObject, handler: (args: z.infer<S>) => Promise<Record<string, unknown>>) {
    const callback = async (args: z.infer<S>) => {
      const started = Date.now(); let outcome = 'ok';
      try {
        const output = await handler(args);
        if (output.valid === false) outcome = 'validation_error';
        return budget(output);
      }
      catch (error) {
        const known = error instanceof ToolError ? error : new ToolError('upstream_unavailable', 'Artifact service is unavailable. Retry later.');
        outcome = known.code;
        return result({ error: { code: known.code, message: known.message } }, true);
      } finally { console.log(JSON.stringify({ tool: name, outcome, latency_ms: Date.now() - started })); }
    };
    server.registerTool<z.ZodObject, S>(name, { description, inputSchema, outputSchema,
      annotations: { readOnlyHint: true, idempotentHint: true, destructiveHint: false, openWorldHint: true } }, callback as ToolCallback<S>);
  }
  register('search_scripts', 'Search title/slug/tags/full description; all words AND tags. Exact/prefix (3+ chars), no interior substrings; tag aliases accepted. matched names text-hit fields only. Marked snippets; get_script has full text.',
    z.strictObject({ type: z.literal('lxc').optional(), query: z.string().optional(), tags: z.array(z.string()).optional(), limit: z.number().int().min(1).max(25).default(10), ...cursorInput, ...revisionInput }),
    z.strictObject({ ...pageOutput, ...truncationOutput, suggestions: z.array(z.strictObject({ query: z.string(), total: z.number() })).optional(), guidance: z.string().optional() }),
    args => queries.search(args));
  register('list_tags', 'List canonical LXC tags/counts. Case-insensitive prefix; follow next_cursor.',
    z.strictObject({ type: z.literal('lxc').optional(), prefix: z.string().optional(), limit: z.number().int().min(1).max(100).default(30), ...cursorInput, ...revisionInput }), z.strictObject(pageOutput),
    args => queries.tags(args));
  register('get_script', 'Read metadata/notes and compact deployment summary. section pages reviewed/observed guidance, never executes probes; follow next_cursor. Evidence opt-in. field recovers exact prose via next_offset; cannot combine with section.',
    z.strictObject({ ...identity, section: z.enum(['effects', 'verification', 'persistence', 'framework']).optional(), include_evidence: z.boolean().optional(), limit: z.number().int().min(1).optional(), ...cursorInput,
      field: z.string().optional().describe('Prose JSON pointer from a truncation handle.'), offset: z.number().int().min(0).optional(), length: z.number().int().min(1).max(8000).optional(), ...revisionInput }),
    z.object({ ...pageOutput, section: z.enum(['effects', 'verification', 'persistence', 'framework']).optional(), context: jsonObject.optional(), evidence: jsonObject.optional(), ...truncationOutput }).catchall(z.unknown()),
    args => queries.script(args));
  register('get_script_variables', 'Default: script-declared descriptors plus other framework_names. scope selects script/framework/all; names selects exact descriptors regardless of scope. Page-local rules; follow next_cursor for descriptors and names. Evidence and advisory GitHub refs are opt-in.',
    z.strictObject({ ...identity, scope: z.enum(['script', 'framework', 'all']).default('script'), names: z.array(z.string()).optional(), include_dynamic: z.boolean().default(false), include_evidence: z.boolean().default(false), limit: z.number().int().min(1).default(100), ...cursorInput, ...revisionInput }),
    z.strictObject({ ...pageOutput, ...truncationOutput, framework_names: z.array(z.string()).optional(), framework_total: z.number().optional(), rules: z.array(jsonObject).optional(), compatibility: jsonObject.optional(), dynamic: jsonObject.optional() }),
    args => queries.variables(args));
  register('build_install_command', 'Validate all accepted inputs, independent of variable scope. Return a POSIX-quoted command; never execute. Explicit inputs are emitted even when equal to defaults; omitted inputs stay omitted. Secrets refused. Git: commit > tag > branch. include_details adds effective values/provenance.',
    z.strictObject(deploymentInput),
    z.object({ valid: z.boolean().optional(), command: z.string().nullable().optional(), effective_values: z.record(z.string(), z.string().nullable()).optional(), errors: z.array(jsonObject).optional(), warnings: z.array(warningOutput).optional(), requested_selection: jsonObject.nullable().optional(), effective_selection: jsonObject.nullable().optional(), installer_tracking_ref: z.literal('main').optional(), installer_pinned: z.literal(false).optional(), execution_context: z.string().optional(), revision: z.string().optional(), ...errorOutput }).strict(),
    args => queries.command(args));
  register('plan_deployment', 'Prepare, never execute: shared command validation, static requested/effective inputs, supplied-override descriptors, deployment summary and unchecked host-facts checklist. include_details adds full descriptors/audit. valid is not host approval.',
    z.strictObject(deploymentInput),
    z.object({ valid: z.boolean().optional(), command: z.string().nullable().optional(), summary: jsonObject.optional(), values: z.array(jsonObject).optional(), script_variable_names: z.array(z.string()).optional(),
      variables: jsonObject.optional(), compatibility: jsonObject.nullable().optional(), deployment: jsonObject.optional(), unresolved: z.record(z.string(), z.array(z.string())).optional(), host_facts: z.object({ status: z.literal('unchecked'), items: z.array(jsonObject) }).optional(),
      errors: z.array(jsonObject).optional(), warnings: z.array(warningOutput).optional(), execution_context: z.string().optional(), revision: z.string().optional(), ...errorOutput, ...truncationOutput }).catchall(z.unknown()),
    args => queries.plan(args));
  register('get_script_source', 'Read exact published source in character chunks. Follow next_offset to null and verify sha256 against the reconstructed UTF-8 bytes. Never execute source.',
    z.strictObject({ ...identity, offset: z.number().int().min(0).default(0), length: z.number().int().min(1).max(8000).default(8000), ...revisionInput }),
    z.strictObject({ text: z.string().optional(), total_chars: z.number().optional(), next_offset: z.number().nullable().optional(), sha256: z.string().optional(), source_url: z.string().nullable().optional(), revision: z.string().optional(), ...errorOutput }),
    args => queries.source(args));
  return server;
}
