import { createMcpHandler, isLegacyRequest, WebStandardStreamableHTTPServerTransport } from '@modelcontextprotocol/server';
import { Artifacts } from './data';
import { GitRefs } from './git-refs';
import { createServer } from './tools';
import { RESULT_BUDGET, result } from './results';

export interface Env { ARTIFACTS_BASE_URL?: string; ALLOWED_ORIGINS?: string; ALLOWED_HOSTS?: string }
const split = (value?: string) => (value ?? '').split(',').map(v => v.trim()).filter(Boolean);
function canonicalHost(value: string) {
  if (!/^[^\s/@?#]+$/.test(value)) return '';
  try { return new URL(`http://${value}`).hostname.toLowerCase().replace(/\.$/, ''); } catch { return ''; }
}
export function checkRequest(request: Request, env: Env): Response | undefined {
  const allowed = split(env.ALLOWED_HOSTS).map(canonicalHost);
  const host = canonicalHost(request.headers.get('host') ?? new URL(request.url).host);
  if (allowed.length && (!host || !allowed.includes(host))) return new Response('Host not allowed', { status: 421 });
  const origin = request.headers.get('origin');
  if (origin !== null && !split(env.ALLOWED_ORIGINS).includes(origin)) return new Response('Origin not allowed', { status: 403 });
}
export function createApp(fetcher: typeof fetch = fetch) {
  const configurations = new Map<string, { handler: ReturnType<typeof createMcpHandler>; data: Artifacts; git: GitRefs }>();
  return { async fetch(request: Request, env: Env = {}): Promise<Response> {
    const rejected = checkRequest(request, env);
    if (rejected) return rejected;
    const path = new URL(request.url).pathname;
    if (path === '/' && request.method === 'GET') return new Response('proxmox-mcp: read-only LXC catalogue. POST /mcp (Streamable HTTP, JSON).');
    if (path !== '/mcp') return new Response('Not found', { status: 404 });
    if (request.method !== 'POST') return new Response('Method not allowed', { status: 405, headers: { Allow: 'POST' } });
    // There is no subscription surface: even the SDK's modern listen router
    // uses SSE regardless of responseMode. Keep this endpoint JSON-only.
    try {
      if ((await request.clone().json())?.method === 'subscriptions/listen') return new Response('Not found', { status: 404 });
    } catch { /* Let the SDK produce its normal malformed-body response. */ }
    const key = env.ARTIFACTS_BASE_URL ?? 'https://scripts-underground.org';
    let active = configurations.get(key);
    if (!active) {
      const data = new Artifacts(key, fetcher);
      const git = new GitRefs(fetcher);
      active = { data, git, handler: createMcpHandler(() => createServer(data, git), { legacy: 'reject', responseMode: 'json', onerror: () => console.error('MCP transport rejected request') }) };
      configurations.set(key, active);
    }
    // The SDK's built-in legacy fallback defaults to SSE. Its public transport
    // supports JSON explicitly; use that transport unmodified for 2025 clients.
    let response: Response;
    if (await isLegacyRequest(request)) {
      const server = createServer(active.data, active.git);
      const transport = new WebStandardStreamableHTTPServerTransport({ sessionIdGenerator: undefined, enableJsonResponse: true });
      try { await server.connect(transport); response = await transport.handleRequest(request); }
      finally { await transport.close(); await server.close(); }
    } else response = await active.handler.fetch(request);
    // SDK validation errors also count toward the tool response budget. They
    // can include long property names before a registered handler is reached.
    if (response.headers.get('content-type')?.includes('application/json')) {
      const text = await response.text();
      try {
        const rpc = JSON.parse(text);
        if (rpc.result?.content && new TextEncoder().encode(JSON.stringify(rpc.result)).length > RESULT_BUDGET) {
          rpc.result = { ...result({ error: { code: 'result_too_large', message: 'Tool result exceeds 24 KiB. Use a smaller request.' } }, true),
            ...(rpc.result.resultType ? { resultType: rpc.result.resultType } : {}),
            ...(rpc.result._meta ? { _meta: rpc.result._meta } : {}) };
          return new Response(JSON.stringify(rpc), { status: response.status, headers: response.headers });
        }
      } catch { /* Preserve SDK response if it is not a JSON-RPC result. */ }
      return new Response(text, { status: response.status, headers: response.headers });
    }
    return response;
  } };
}
export default createApp();
