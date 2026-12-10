import { createMcpHandler, DEFAULT_MAX_REQUEST_BODY_SIZE, isLegacyRequest, WebStandardStreamableHTTPServerTransport } from '@modelcontextprotocol/server';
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

function withCors(response: Response, origin: string | null): Response {
  const headers = new Headers(response.headers);
  headers.append('Vary', 'Origin');
  if (origin !== null) headers.set('Access-Control-Allow-Origin', origin);
  return new Response(response.body, { status: response.status, statusText: response.statusText, headers });
}

async function admitMcpBody(request: Request, maxBytes: number): Promise<{ request: Request; parsedBody?: unknown } | Response> {
  const tooLarge = () => new Response('MCP request body too large', { status: 413 });
  if (Number(request.headers.get('content-length')) > maxBytes) return tooLarge();
  if (!request.body) return { request };
  const reader = request.body.getReader();
  const decoder = new TextDecoder();
  let text = '', received = 0;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      received += value.byteLength;
      if (received > maxBytes) {
        void reader.cancel().catch(() => {});
        return tooLarge();
      }
      text += decoder.decode(value, { stream: true });
    }
    text += decoder.decode();
  } catch { return new Response('Cannot read MCP request body', { status: 400 }); }
  finally { reader.releaseLock(); }
  try { return { request, parsedBody: JSON.parse(text) }; }
  catch {
    // Keep the SDK's malformed-body response without retaining a tee of the
    // original stream. Only already-bounded bytes can reach this branch.
    return { request: new Request(request.url, { method: request.method, headers: request.headers, signal: request.signal, body: text }) };
  }
}

export function createApp(fetcher: typeof fetch = fetch, maxRequestBytes = DEFAULT_MAX_REQUEST_BODY_SIZE) {
  const configurations = new Map<string, { handler: ReturnType<typeof createMcpHandler>; data: Artifacts; git: GitRefs }>();
  async function postMcp(request: Request, env: Env): Promise<Response> {
    const admitted = await admitMcpBody(request, maxRequestBytes);
    if (admitted instanceof Response) return admitted;
    const { parsedBody } = admitted;
    // There is no subscription surface: even the SDK's modern listen router
    // uses SSE regardless of responseMode. Keep this endpoint JSON-only.
    if (parsedBody && typeof parsedBody === 'object' && 'method' in parsedBody && parsedBody.method === 'subscriptions/listen') {
      return new Response('Not found', { status: 404 });
    }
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
    if (await isLegacyRequest(admitted.request, parsedBody)) {
      const server = await createServer(active.data, active.git);
      const transport = new WebStandardStreamableHTTPServerTransport({ sessionIdGenerator: undefined, enableJsonResponse: true });
      try { await server.connect(transport); response = await transport.handleRequest(admitted.request, { parsedBody }); }
      finally { await transport.close(); await server.close(); }
    } else response = await active.handler.fetch(admitted.request, { parsedBody });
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
  }
  return { async fetch(request: Request, env: Env = {}): Promise<Response> {
    const rejected = checkRequest(request, env);
    const path = new URL(request.url).pathname;
    if (rejected) return path === '/mcp' ? withCors(rejected, null) : rejected;
    if (path === '/' && request.method === 'GET') return new Response('proxmox-mcp: read-only LXC catalogue. POST /mcp (Streamable HTTP, JSON).');
    if (path !== '/mcp') return new Response('Not found', { status: 404 });
    const origin = request.headers.get('origin');
    if (request.method === 'OPTIONS' && origin !== null) {
      return withCors(new Response(null, { status: 204, headers: {
        'Access-Control-Allow-Methods': 'POST',
        'Access-Control-Allow-Headers': 'Content-Type, MCP-Protocol-Version, Mcp-Method, Mcp-Name',
      } }), origin);
    }
    if (request.method !== 'POST') return withCors(new Response('Method not allowed', { status: 405, headers: { Allow: 'POST' } }), origin);
    return withCors(await postMcp(request, env), origin);
  } };
}
export default createApp();
