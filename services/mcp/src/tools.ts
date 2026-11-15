import { McpServer, SUPPORTED_PROTOCOL_VERSIONS, type ToolCallback } from '@modelcontextprotocol/server';
import * as z from 'zod/v4';
import { Artifacts, ToolError } from './data';
import { GitRefs } from './git-refs';
import { budget, result, SERVER_INFO } from './results';
import { Queries } from './queries';
const identity = { type: z.literal('lxc'), slug: z.string().regex(/^[a-z0-9][a-z0-9._-]*$/) };
const revisionInput = { revision: z.string().regex(/^[a-f0-9]{16}$/).optional().describe('Pin catalogue and validation only, not installer downloads. Commands keep following mirror main for framework updates.') };
const cursorInput = { cursor: z.string().optional().describe('Opaque next_cursor from the preceding page; keep filters unchanged.') };
const jsonObject = z.record(z.string(), z.unknown());
const warningOutput = z.union([
  z.string(),
  z.strictObject({ code: z.literal('empty_uses_default'), message: z.string(), variable: z.string(), default_value: z.string().nullable(), default: jsonObject }),
  z.strictObject({ code: z.literal('selection_shadowed'), message: z.string(), requested_selection: jsonObject.optional(), effective_selection: jsonObject.optional(), blocking_variable: z.string().optional(), default: jsonObject.optional() })
]);
const errorOutput = { error: z.strictObject({ code: z.string(), message: z.string() }).optional() };
const listOutput = z.strictObject({ items: z.array(z.unknown()).optional(), total: z.number().optional(), next_cursor: z.string().nullable().optional(), revision: z.string().optional(), suggestions: z.array(z.strictObject({ query: z.string(), total: z.number() })).optional(), guidance: z.string().optional(), ...errorOutput });
export function createServer(data: Artifacts, git = new GitRefs()) {
  const queries = new Queries(data, git);
  const server = new McpServer(SERVER_INFO, {
    supportedProtocolVersions: ['2026-07-28', ...SUPPORTED_PROTOCOL_VERSIONS],
    capabilities: { tools: { listChanged: false } },
    instructions: 'Read-only LXC discovery. Search, read the script and all variable pages, then build a command. Commands are text only: run as root on the Proxmox host, never inside a container. Follow next_cursor; pin revision for coherent reads. Sensitive inputs must be configured locally, never sent to an agent.'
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
  register('search_scripts', 'Search LXC words case-insensitively across title, slug, tags and description. All query words AND all tags must match. Exact words rank above prefixes (3+ characters); never interior substrings. Tags accept canonical IDs and documented aliases. Empty results may include spelling suggestions. Example: {"query":"jellyfin"}.',
    z.strictObject({ type: z.literal('lxc').optional(), query: z.string().optional(), tags: z.array(z.string()).optional(), limit: z.number().int().min(1).max(25).default(25), ...cursorInput, ...revisionInput }), listOutput,
    args => queries.search(args));
  register('list_tags', 'List canonical LXC tags and script counts; prefix is case-insensitive. Search tag filters use AND. Follow next_cursor to read all tags.',
    z.strictObject({ type: z.literal('lxc').optional(), prefix: z.string().optional(), limit: z.number().int().min(1).max(100).default(100), ...cursorInput, ...revisionInput }), listOutput,
    args => queries.tags(args));
  register('get_script', 'Read LXC metadata, complete notes, links, execution context and variable names. Example: {"type":"lxc","slug":"cops"}.',
    z.strictObject({ ...identity, ...revisionInput }), z.object({ ...errorOutput }).catchall(z.unknown()),
    args => queries.script(args));
  register('get_script_variables', 'Read accepted variables, defaults and constraints, including inherited LXC inputs. Compact by default; include_evidence adds origin and source citations. Rule references resolve in the response rules array. Follow every next_cursor. Dynamic GitHub suggestions are advisory.',
    z.strictObject({ ...identity, include_dynamic: z.boolean().default(false), include_evidence: z.boolean().default(false), limit: z.number().int().min(1).default(100), ...cursorInput, ...revisionInput }),
    z.strictObject({ ...listOutput.shape, rules: z.array(jsonObject).optional(), compatibility: jsonObject.optional(), dynamic: jsonObject.optional() }),
    args => queries.variables(args));
  register('build_install_command', 'Validate descriptor values and return a POSIX-quoted command, never execute it. Only non-default overrides are emitted. Sensitive variables are refused. Git precedence is commit > tag > branch.',
    z.strictObject({ ...identity, mirror: z.enum(['github', 'codeberg']), values: z.record(z.string(), z.string()), ...revisionInput }),
    z.object({ valid: z.boolean().optional(), command: z.string().nullable().optional(), effective_values: z.record(z.string(), z.string().nullable()).optional(), errors: z.array(jsonObject).optional(), warnings: z.array(warningOutput).optional(), requested_selection: jsonObject.nullable().optional(), effective_selection: jsonObject.nullable().optional(), installer_tracking_ref: z.literal('main').optional(), installer_pinned: z.literal(false).optional(), execution_context: z.string().optional(), revision: z.string().optional(), ...errorOutput }).strict(),
    args => queries.command(args));
  register('get_script_source', 'Read exact published source in character chunks. Follow next_offset to null and verify sha256 against the reconstructed UTF-8 bytes. Never execute source.',
    z.strictObject({ ...identity, offset: z.number().int().min(0).default(0), length: z.number().int().min(1).max(8000).default(8000), ...revisionInput }),
    z.strictObject({ text: z.string().optional(), total_chars: z.number().optional(), next_offset: z.number().nullable().optional(), sha256: z.string().optional(), source_url: z.string().nullable().optional(), revision: z.string().optional(), ...errorOutput }),
    args => queries.source(args));
  return server;
}
