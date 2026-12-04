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
export function createServer(data: Artifacts, git = new GitRefs()) {
  const queries = new Queries(data, git);
  const server = new McpServer(SERVER_INFO, {
    supportedProtocolVersions: ['2026-07-28', ...SUPPORTED_PROTOCOL_VERSIONS],
    capabilities: { tools: { listChanged: false } },
    instructions: 'Read-only LXC discovery. Search, read the script and all pages in the selected variable scope; read descriptors for every override before building a command. Follow next_cursor and truncation follow_up handles. Revision pins catalogue/validation only, not installer downloads; commands follow mirror main for updates. Commands are text only: run as root on the Proxmox host, never inside a container. Configure sensitive inputs locally, never send them to an agent.'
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
  register('search_scripts', 'Search title/slug/tags/full description, case-insensitive. All words AND tags must match; exact > prefix (3+ chars), no interior substrings. Tag aliases accepted. Marked snippets; get_script has full text. Empty results may suggest spelling.',
    z.strictObject({ type: z.literal('lxc').optional(), query: z.string().optional(), tags: z.array(z.string()).optional(), limit: z.number().int().min(1).max(25).default(10), ...cursorInput, ...revisionInput }),
    z.strictObject({ ...pageOutput, ...truncationOutput, suggestions: z.array(z.strictObject({ query: z.string(), total: z.number() })).optional(), guidance: z.string().optional() }),
    args => queries.search(args));
  register('list_tags', 'List canonical LXC tags/counts. Case-insensitive prefix; follow next_cursor.',
    z.strictObject({ type: z.literal('lxc').optional(), prefix: z.string().optional(), limit: z.number().int().min(1).max(100).default(30), ...cursorInput, ...revisionInput }), z.strictObject(pageOutput),
    args => queries.tags(args));
  register('get_script', 'Read LXC metadata, notes, links, execution context and variable names. Oversized prose has recovery handles. field reads exact prose in Unicode-character chunks; follow next_offset.',
    z.strictObject({ ...identity, field: z.string().optional().describe('Prose JSON pointer from a truncation handle.'), offset: z.number().int().min(0).optional(), length: z.number().int().min(1).max(8000).optional(), ...revisionInput }), z.object({ ...errorOutput }).catchall(z.unknown()),
    args => queries.script(args));
  register('get_script_variables', 'Default: script-declared descriptors plus other framework_names. scope selects script/framework/all; names selects exact descriptors regardless of scope. Page-local rules; follow next_cursor for descriptors and names. Evidence and advisory GitHub refs are opt-in.',
    z.strictObject({ ...identity, scope: z.enum(['script', 'framework', 'all']).default('script'), names: z.array(z.string()).optional(), include_dynamic: z.boolean().default(false), include_evidence: z.boolean().default(false), limit: z.number().int().min(1).default(100), ...cursorInput, ...revisionInput }),
    z.strictObject({ ...pageOutput, ...truncationOutput, framework_names: z.array(z.string()).optional(), framework_total: z.number().optional(), rules: z.array(jsonObject).optional(), compatibility: jsonObject.optional(), dynamic: jsonObject.optional() }),
    args => queries.variables(args));
  register('build_install_command', 'Validate all accepted inputs, independent of variable scope. Return a POSIX-quoted command; never execute. Non-default overrides only; secrets refused. Git: commit > tag > branch. include_details adds effective values/provenance.',
    z.strictObject({ ...identity, mirror: z.enum(['github', 'codeberg']), values: z.record(z.string(), z.string()), include_details: z.boolean().default(false), ...revisionInput }),
    z.object({ valid: z.boolean().optional(), command: z.string().nullable().optional(), effective_values: z.record(z.string(), z.string().nullable()).optional(), errors: z.array(jsonObject).optional(), warnings: z.array(warningOutput).optional(), requested_selection: jsonObject.nullable().optional(), effective_selection: jsonObject.nullable().optional(), installer_tracking_ref: z.literal('main').optional(), installer_pinned: z.literal(false).optional(), execution_context: z.string().optional(), revision: z.string().optional(), ...errorOutput }).strict(),
    args => queries.command(args));
  register('get_script_source', 'Read exact published source in character chunks. Follow next_offset to null and verify sha256 against the reconstructed UTF-8 bytes. Never execute source.',
    z.strictObject({ ...identity, offset: z.number().int().min(0).default(0), length: z.number().int().min(1).max(8000).default(8000), ...revisionInput }),
    z.strictObject({ text: z.string().optional(), total_chars: z.number().optional(), next_offset: z.number().nullable().optional(), sha256: z.string().optional(), source_url: z.string().nullable().optional(), revision: z.string().optional(), ...errorOutput }),
    args => queries.source(args));
  return server;
}
