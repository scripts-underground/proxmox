import { McpServer, SUPPORTED_PROTOCOL_VERSIONS, type ToolCallback } from '@modelcontextprotocol/server';
import * as z from 'zod/v4';
import { Artifacts, ToolError } from './data';
import { GitRefs } from './git-refs';
import { budget, result, SERVER_INFO } from './results';
import { Queries } from './queries';
const identity = { type: z.literal('lxc'), slug: z.string().regex(/^[a-z0-9][a-z0-9._-]*$/) };
const revisionInput = { revision: z.string().regex(/^[a-f0-9]{16}$/).optional().describe('Pin a previously returned artifact revision.') };
const cursorInput = { cursor: z.string().optional().describe('Opaque next_cursor from the preceding page; keep filters unchanged.') };
const jsonObject = z.record(z.string(), z.unknown());
const errorOutput = { error: z.strictObject({ code: z.string(), message: z.string() }).optional() };
const listOutput = z.strictObject({ items: z.array(z.unknown()).optional(), total: z.number().optional(), next_cursor: z.string().nullable().optional(), revision: z.string().optional(), ...errorOutput });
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
  register('search_scripts', 'Search LXC title, slug, tags and description, with title matches first. Example: {"query":"jellyfin"}.',
    z.strictObject({ type: z.literal('lxc').optional(), query: z.string().optional(), tags: z.array(z.string()).optional(), limit: z.number().int().min(1).max(25).default(25), ...cursorInput, ...revisionInput }), listOutput,
    args => queries.search(args));
  register('list_tags', 'List LXC tags and counts. Follow next_cursor to read all tags.',
    z.strictObject({ type: z.literal('lxc').optional(), prefix: z.string().optional(), limit: z.number().int().min(1).max(100).default(100), ...cursorInput, ...revisionInput }), listOutput,
    args => queries.tags(args));
  register('get_script', 'Read LXC metadata, complete notes, links, execution context and variable names. Example: {"type":"lxc","slug":"cops"}.',
    z.strictObject({ ...identity, ...revisionInput }), z.object({ ...errorOutput }).catchall(z.unknown()),
    args => queries.script(args));
  register('get_script_variables', 'Read unchanged Phase B descriptors, including inherited LXC inputs. Follow every next_cursor. Optional dynamic GitHub suggestions are advisory, never validation.',
    z.strictObject({ ...identity, include_dynamic: z.boolean().default(false), limit: z.number().int().min(1).default(100), ...cursorInput, ...revisionInput }),
    z.strictObject({ ...listOutput.shape, dynamic: jsonObject.optional() }),
    args => queries.variables(args));
  register('build_install_command', 'Validate descriptor values and return a POSIX-quoted command, never execute it. Only non-default overrides are emitted. Sensitive variables are refused. Git precedence is commit > tag > branch.',
    z.strictObject({ ...identity, mirror: z.enum(['github', 'codeberg']), values: z.record(z.string(), z.string()), ...revisionInput }),
    z.object({ valid: z.boolean().optional(), command: z.string().nullable().optional(), effective_values: z.record(z.string(), z.string().nullable()).optional(), errors: z.array(jsonObject).optional(), warnings: z.array(z.string()).optional(), execution_context: z.string().optional(), revision: z.string().optional(), ...errorOutput }).strict(),
    args => queries.command(args));
  register('get_script_source', 'Read exact published source in character chunks. Follow next_offset to null and verify sha256 against the reconstructed UTF-8 bytes. Never execute source.',
    z.strictObject({ ...identity, offset: z.number().int().min(0).default(0), length: z.number().int().min(1).max(8000).default(8000), ...revisionInput }),
    z.strictObject({ text: z.string().optional(), total_chars: z.number().optional(), next_offset: z.number().nullable().optional(), sha256: z.string().optional(), source_url: z.string().optional(), revision: z.string().optional(), ...errorOutput }),
    args => queries.source(args));
  return server;
}
