import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createApp } from '../src/index';
import { sha256, type Detail } from '../src/data';
import { RESULT_BUDGET } from '../src/results';
import { Client, StreamableHTTPClientTransport } from '@modelcontextprotocol/client';
import { AjvJsonSchemaValidator } from '@modelcontextprotocol/client/validators/ajv';

async function fixture(change: (detail: Detail) => void = () => {}, fetchRefs: typeof fetch = async () => Response.json([{ name: 'v1' }])) {
  const revision = '1234567890abcdef';
  const newerRevision = 'abcdef1234567890';
  const prefix = `agent/v1/${revision}/`;
  const source = '\ufeff' + 'hello \u00e9 \ud83d\ude80 "\\\n'.repeat(3000);
  const sourceBytes = new TextEncoder().encode(source);
  const variables = [
    { name: 'var_lxc_git_repo', origin: 'script', label: 'Repository', help: null, sensitive: false, default: { kind: 'literal', value: 'owner/repo', operator: ':-' }, empty_semantics: 'uses_default', domain: { kind: 'git_repo' }, evidence: [{ file: 'fixture', line: 1 }] },
    { name: 'var_lxc_git_tag', origin: 'script', label: 'Tag', help: null, sensitive: false, default: { kind: 'literal', value: '', operator: ':-' }, empty_semantics: 'uses_default', domain: { kind: 'git_ref', allow_empty: true }, evidence: [{ file: 'fixture', line: 2 }] }
  ];
  const detail = { schema_version: 1, type: 'lxc', slug: 'fixture', id: 'lxc/fixture', title: 'Fixture', description: '', tags: [], cpu: 1, ram: 512, disk: 4, port: 80, flags: {}, url: 'https://fixture/lxc/fixture', notes_markdown: '', links: { repo: null, site: null }, execution_context: 'run as root on the Proxmox host', variables,
    source: { path: 'scripts/lxc/fixture.sh', artifact_path: 'source/lxc/fixture.sh', sha256: await sha256(sourceBytes) } } as Detail;
  change(detail);
  const files = new Map([[`${prefix}scripts/lxc/fixture.json`, JSON.stringify(detail)], [`${prefix}source/lxc/fixture.sh`, source],
    [`${prefix}index.json`, JSON.stringify({ schema_version: 1, scripts: [detail] })], [`${prefix}tags.json`, JSON.stringify({ media: 1 })]]);
  const artifacts = await Promise.all([...files].map(async ([path, body]) => ({ path, sha256: await sha256(new TextEncoder().encode(body)) })));
  let dynamicCalls = 0;
  let manifestCalls = 0, publishedRevision = revision;
  function publishCodeberg() { publishedRevision = newerRevision; }
  const fetcher: typeof fetch = async (input, init) => {
    const url = String(input);
    if (url.startsWith('https://api.github.com')) { dynamicCalls++; return fetchRefs(input, init); }
    const path = new URL(url).pathname.slice(1);
    if (path.endsWith('manifest.json')) {
      manifestCalls++;
      const mirrors = { github: { url: 'https://public.example/main' },
        ...(publishedRevision === newerRevision ? { codeberg: { url: 'https://codeberg.example/main' } } : {}) };
      return Response.json({ schema_version: 1, revision: publishedRevision, mirrors,
        artifacts: artifacts.map(a => ({ ...a, path: a.path.replace(revision, publishedRevision) })),
        generated_at: '2026-11-14T00:00:00Z', counts: { scripts: 1, lxc: 1, tags: 1 } });
    }
    const bytes = files.get(path.replace(`agent/v1/${newerRevision}/`, prefix));
    return bytes === undefined ? new Response('', { status: 404 }) : new Response(bytes);
  };
  return { app: createApp(fetcher), source, dynamicCalls: () => dynamicCalls, manifestCalls: () => manifestCalls, revision, newerRevision, publishCodeberg };
}
const env = { ARTIFACTS_BASE_URL: 'https://fixture', ALLOWED_HOSTS: 'fixture', ALLOWED_ORIGINS: 'https://inspector.test' };
function rpc(method: string, args?: unknown) {
  return new Request('http://fixture/mcp', { method: 'POST', headers: { 'Content-Type': 'application/json', Accept: 'application/json, text/event-stream', 'MCP-Protocol-Version': '2025-11-25' },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params: args }) });
}
test('initialize reports MCP server version 0.1.0', async () => {
  const { app } = await fixture();
  const response = await app.fetch(rpc('initialize', {
    protocolVersion: '2025-11-25', capabilities: {}, clientInfo: { name: 'fixture', version: '1' },
  }), env);
  assert.equal(response.status, 200);
  const { result } = await response.json();
  assert.equal(result.serverInfo.version, '0.1.0');
});
test('tool input caps reject an oversized query and override record', async t => {
  const { app, manifestCalls } = await fixture();
  const identity = { type: 'lxc', slug: 'fixture' };
  const values = Object.fromEntries(Array.from({ length: 65 }, (_, i) => [`var_${i}`, 'value']));
  for (const [name, args] of [
    ['search_scripts', { query: 'x'.repeat(300) }],
    ['build_install_command', { ...identity, values }],
    ['plan_deployment', { ...identity, values }],
  ] as const) await t.test(name, async () => {
    const response = await app.fetch(rpc('tools/call', { name, arguments: args }), env);
    const { result } = await response.json();
    assert.equal(result?.structuredContent?.error?.code, 'invalid_value');
    assert.equal(result.isError, true);
  });
  assert.equal(manifestCalls(), 0, 'size checks run before artifact lookup');
});
test('search_scripts returns a warning and matches the first 16 distinct words', async () => {
  const tokens = Array.from({ length: 40 }, (_, i) => `w${i}`);
  const { app } = await fixture(detail => { detail.description = tokens.slice(0, 16).join(' '); });
  const response = await app.fetch(rpc('tools/call', { name: 'search_scripts', arguments: { query: tokens.join(' ') } }), env);
  const { result } = await response.json();
  assert.notEqual(result.isError, true, JSON.stringify(result));
  assert.equal(result.structuredContent.total, 1);
  assert.match(result.structuredContent.warnings?.[0] ?? '', /first 16 distinct words/i);
});
test('allowed browser origin can preflight and read MCP POST responses', async () => {
  const { app } = await fixture();
  const origin = 'https://inspector.test';
  const options = (headers: Record<string, string> = {}) => new Request('http://fixture/mcp', { method: 'OPTIONS', headers: {
    Origin: origin, 'Access-Control-Request-Method': 'POST', 'Access-Control-Request-Headers': 'content-type,mcp-protocol-version,mcp-method,mcp-name', ...headers,
  } });
  const reply = await app.fetch(options(), env);
  assert.equal(reply.status, 204);
  assert.equal(reply.headers.get('access-control-allow-origin'), origin);
  assert.equal(reply.headers.get('access-control-allow-methods'), 'POST');
  for (const header of ['content-type', 'mcp-protocol-version', 'mcp-method', 'mcp-name']) {
    assert.ok(reply.headers.get('access-control-allow-headers')?.toLowerCase().split(/,\s*/).includes(header));
  }
  assert.equal((await app.fetch(options({ Origin: 'https://other.test' }), env)).status, 403);
  assert.equal((await app.fetch(options({ Host: 'other.test' }), env)).status, 421);

  const post = rpc('tools/list');
  post.headers.set('origin', origin);
  const result = await app.fetch(post, env);
  assert.equal(result.status, 200);
  assert.equal(result.headers.get('access-control-allow-origin'), origin);
  assert.match(result.headers.get('vary') ?? '', /\borigin\b/i);
  assert.ok((await result.json()).result.tools.length);
  assert.equal((await app.fetch(rpc('tools/list'), env)).headers.has('access-control-allow-origin'), false);
  const malformed = new Request('http://fixture/mcp', { method: 'POST', headers: post.headers, body: '{' });
  assert.equal((await app.fetch(malformed, env)).headers.get('access-control-allow-origin'), origin);
});
test('shared GitHub cache survives fresh per-request MCP servers', async () => {
  const { app, dynamicCalls } = await fixture();
  for (let i = 0; i < 2; i++) {
    const response = await app.fetch(rpc('tools/call', { name: 'get_script_variables', arguments: { type: 'lxc', slug: 'fixture', include_dynamic: true } }), env);
    const body = await response.json();
    assert.equal(body.result.structuredContent.dynamic.status, 'available');
    assert.deepEqual(body.result.structuredContent.dynamic.tags, ['v1']);
    assert.equal(body.result.structuredContent.items[1].domain.suggestions, undefined, 'dynamic suggestions are not duplicated');
  }
  assert.equal(dynamicCalls(), 2, 'one tags and one branches fetch, shared across HTTP requests');
});
async function variablePage(app: ReturnType<typeof createApp>) {
  const response = await app.fetch(rpc('tools/call', { name: 'get_script_variables', arguments: { type: 'lxc', slug: 'fixture', include_dynamic: true } }), env);
  assert.equal(response.status, 200);
  const { result } = await response.json();
  assert.notEqual(result.isError, true);
  assert.deepEqual(result.structuredContent.items.map((item: { name: string }) => item.name), ['var_lxc_git_repo', 'var_lxc_git_tag']);
  return result.structuredContent;
}
function gitRefGate() {
  let open!: () => void;
  const wait = new Promise<void>(resolve => { open = resolve; });
  return { wait, open };
}
test('optional GitHub deadline covers headers and body and preserves the variable page', async t => {
  for (const stall of ['headers', 'body']) await t.test(stall, { timeout: 5000 }, async t => {
    t.mock.timers.enable({ apis: ['setTimeout'] });
    const started = gitRefGate(), headers = gitRefGate(), bodyStarted = gitRefGate(), bodyDone = gitRefGate();
    const signals: (AbortSignal | null | undefined)[] = [];
    let cancelled = false;
    const { app, dynamicCalls } = await fixture(undefined, async (input, init) => {
      signals.push(init?.signal);
      if (String(input).includes('/branches?')) return Response.json([{ name: 'main' }]);
      started.open();
      await headers.wait;
      return new Response(new ReadableStream({
        async pull(controller) {
          bodyStarted.open();
          await bodyDone.wait;
          if (!cancelled) { controller.enqueue(new TextEncoder().encode('[{"name":"v1"}]')); controller.close(); }
        },
        cancel() { cancelled = true; },
      }, { highWaterMark: 0 }));
    });
    const page = variablePage(app);
    try {
      await started.wait;
      assert.ok(signals[0], 'GitHub requests must receive an abort signal');
      assert.equal(signals[0], signals[1], 'both lists share one deadline');
      t.mock.timers.tick(1000);
      assert.equal(signals[0].aborted, false);
      if (stall === 'body') { headers.open(); await bodyStarted.wait; }
      t.mock.timers.tick(500);
      assert.deepEqual((await page).dynamic, { status: 'unavailable' });
      assert.equal(signals[0].aborted, true);
      if (stall === 'body') assert.equal(cancelled, true);
      assert.deepEqual((await variablePage(app)).dynamic, { status: 'unavailable' });
      assert.equal(dynamicCalls(), 2, 'no partial suggestions and no warm refetch');
    } finally { headers.open(); bodyDone.open(); await page; }
  });
});
test('optional GitHub body cap counts actual streamed bytes without dropping the variable page', async () => {
  let reads = 0, cancelled = false;
  const chunk = new TextEncoder().encode(' '.repeat(64 * 1024));
  const { app } = await fixture(undefined, async input => String(input).includes('/branches?') ? Response.json([{ name: 'main' }]) :
    new Response(new ReadableStream({
      pull(controller) {
        if (++reads < 7) controller.enqueue(chunk);
        else { controller.enqueue(new TextEncoder().encode('[{"name":"v1"}]')); controller.close(); }
      },
      cancel() { cancelled = true; },
    }, { highWaterMark: 0 }), { headers: { 'Content-Length': '20' } }));
  assert.deepEqual((await variablePage(app)).dynamic, { status: 'unavailable' });
  assert.equal(reads, 5, 'read stops as soon as the 256 KiB cap is crossed');
  assert.equal(cancelled, true);
});
test('SDK client validates all schemas on compact/detail/error/truncation paths', async () => {
  const deployment = { authored: { status: 'not_authored' }, observed: { status: 'partial', counts: {} }, conflicts: [],
    framework: { artifact_path: 'framework/lxc.json' }, sections: { effects: { artifact_path: 'deployment/lxc/fixture/effects.json', total: 0 } } };
  const { app } = await fixture(detail => {
    Object.assign(detail, { deployment });
    detail.notes_markdown = '\u00e9\ud83d\ude80\\"\n'.repeat(6000);
    detail.description = 'A media server. '.repeat(30);
    detail.variables[0].help = detail.notes_markdown;
    detail.variables.push({ ...detail.variables[0], name: 'var_brg', origin: 'framework', help: null, domain: { kind: 'string' } });
  });
  const client = new Client({ name: 'schema-regression', version: '1' });
  const checked = new Set<string>();
  try {
    await client.connect(new StreamableHTTPClientTransport(new URL('http://fixture/mcp'), {
      fetch: async (input, init) => app.fetch(new Request(input, init), env)
    }));
    const tools = (await client.listTools()).tools;
    const validators = new Map(tools.map(tool => [tool.name, new AjvJsonSchemaValidator().getValidator(tool.outputSchema!)]));
    for (const [name, wrong] of [
      ['search_scripts', { items: [{ slug: 'fixture', title: 'Fixture', tags: [], snippet: 'Server', matched: [false] }] }],
      ['get_script', { framework_variable_names: [42] }],
      ['get_script_variables', { items: [{ name: 'var_brg', label: 42, default: {}, domain: {} }] }],
      ['plan_deployment', { values: [{ name: 'var_ctid', effective: null, emitted: 'yes' }] }],
      ['plan_deployment', { host_facts: { status: 'unchecked', items: [{ id: 'ctid_available', target: [], requirement: 'Check ID.' }] } }],
      ['plan_deployment', { host_facts: { status: 'unchecked', items: [{ id: 'ctid_available', target: { var_ctid: null } }] } }],
      ['build_install_command', { errors: [{ code: 'invalid_value', variable: 'var_cpu', message: false, guidance: 'Read the descriptor.' }] }],
    ] as const) assert.equal(validators.get(name)!(wrong).valid, false, name);
    for (const name of ['build_install_command', 'plan_deployment']) {
      const validate = validators.get(name)!;
      assert.equal(validate({ installer_tracking_ref: 'main', installer_pinned: false }).valid, true, name);
      assert.equal(validate({ installer_tracking_ref: 'release' }).valid, false, name);
      assert.equal(validate({ installer_pinned: true }).valid, false, name);
    }
    assert.equal(validators.get('search_scripts')!({ next_cursor: null }).valid, true);
    assert.equal(validators.get('plan_deployment')!({ values: [{ name: 'var_ctid', effective: null, emitted: false }] }).valid, true);
    const identity = { type: 'lxc', slug: 'fixture' };
    async function call(name: string, args: Record<string, unknown>) {
      const response = await client.callTool({ name, arguments: args });
      assert.ok(response.structuredContent, JSON.stringify(response));
      const validated = validators.get(name)!(response.structuredContent);
      assert.ok(validated.valid, validated.errorMessage);
      assert.deepEqual(JSON.parse((response.content[0] as { text: string }).text), response.structuredContent);
      checked.add(name); return { ...response, structuredContent: response.structuredContent as Record<string, unknown> };
    }
    const found = await call('search_scripts', { query: 'media server' });
    assert.match((found.structuredContent!.items as { snippet: string }[])[0].snippet, /\[truncated\]/);
    await call('search_scripts', { query: 'absent' });
    await call('list_tags', {});
    const script = await call('get_script', identity);
    assert.deepEqual(script.structuredContent!.framework_variable_names, ['var_brg']);
    assert.deepEqual(script.structuredContent!.deployment, { authored: deployment.authored, observed: deployment.observed,
      framework: deployment.framework, sections: { effects: { total: 0 } } }, 'compact deployment metadata survives the output schema');
    assert.ok(script.structuredContent!.truncated);
    const prose = await call('get_script', { ...identity, field: '/notes_markdown' });
    assert.ok(prose.structuredContent!.next_offset);
    for (const scope of ['script', 'framework', 'all']) {
      await call('get_script_variables', { ...identity, scope });
      await call('get_script_variables', { ...identity, scope, include_evidence: true, include_dynamic: true, limit: 1 });
    }
    const variables = await call('get_script_variables', { ...identity, names: ['var_lxc_git_repo'] });
    assert.ok(variables.structuredContent!.truncated);
    for (const include_details of [false, true]) {
      await call('build_install_command', { ...identity, mirror: 'github', values: {}, include_details });
      await call('build_install_command', { ...identity, mirror: 'github', values: { unknown: 'NEVER_ECHO_THIS' }, include_details });
      const unavailable = await call('build_install_command', { ...identity, mirror: 'codeberg', values: {}, include_details });
      assert.equal(unavailable.isError, true);
      assert.deepEqual(unavailable.structuredContent!.error, { code: 'invalid_value', message: 'Unknown mirror. Valid mirrors: github.' });
      await call('plan_deployment', { ...identity, mirror: 'github', values: {}, include_details });
    }
    await call('get_script_source', identity);
    await call('get_script_source', { ...identity, offset: 999999 });
    for (const tool of tools) {
      const args = ['build_install_command', 'plan_deployment'].includes(tool.name) ? { ...identity, mirror: 'github', values: {} }
        : ['search_scripts', 'list_tags'].includes(tool.name) ? {} : identity;
      const error = await call(tool.name, { ...args, revision: '0000000000000000' });
      assert.equal(error.isError, true); assert.equal((error.structuredContent!.error as { code: string }).code, 'revision_unavailable');
    }
    assert.equal((await call('get_script_variables', { ...identity, names: ['unknown'] })).isError, true);
    assert.equal((await call('get_script', { ...identity, field: '/variables/0/default' })).isError, true);
    assert.equal(checked.size, 7);
  } finally { await client.close(); }
});
test('source chunks obey byte budget and round-trip BOM, Unicode and escaped text', async () => {
  const { app, source } = await fixture();
  let offset: number | null = 0, joined = '', pages = 0;
  do {
    const response = await app.fetch(rpc('tools/call', { name: 'get_script_source', arguments: { type: 'lxc', slug: 'fixture', length: 8000, offset } }), env);
    const body = await response.json();
    assert.ok(Buffer.byteLength(JSON.stringify(body.result)) <= RESULT_BUDGET);
    const data = body.result.structuredContent;
    assert.equal(data.source_url, null, 'no public site URL means no public provenance URL');
    assert.ok(!body.result.isError, JSON.stringify(body));
    joined += data.text; offset = data.next_offset; pages++;
  } while (offset !== null);
  assert.equal(joined, source); assert.ok(pages > 1);
});
test('compact variable projection preserves semantics, rules and opt-in evidence', async () => {
  const { app } = await fixture();
  for (const include_evidence of [false, true]) {
    const response = await app.fetch(rpc('tools/call', { name: 'get_script_variables', arguments: { type: 'lxc', slug: 'fixture', include_evidence } }), env);
    const body = await response.json(), v = body.result.structuredContent.items[0];
    assert.equal(v.default.operator, ':-'); assert.equal(v.default.empty_semantics, undefined, 'operator conveys the empty-input behavior without duplication');
    assert.equal(v.sensitive, undefined); assert.equal(v.help, undefined);
    assert.equal(v.origin, include_evidence ? 'script' : undefined);
    assert.equal(Boolean(v.evidence), include_evidence);
  }
});
test('changing artifact configuration never tears down a concurrent request', async () => {
  const { app } = await fixture();
  const responses = await Promise.all(Array.from({ length: 12 }, (_, i) => app.fetch(rpc('tools/call', { name: 'get_script_variables', arguments: { type: 'lxc', slug: 'fixture' } }), { ...env, ARTIFACTS_BASE_URL: `https://fixture-${i % 2}` })));
  for (const response of responses) {
    assert.equal(response.status, 200); const body = await response.json(); assert.ok(!body.result.isError, JSON.stringify(body));
  }
});
test('all routing checks apply before MCP, and SDK validation cannot exceed budget', async () => {
  const { app } = await fixture();
  assert.equal((await app.fetch(new Request('http://fixture/'), env)).status, 200);
  assert.equal((await app.fetch(new Request('http://evil/'), env)).status, 421);
  assert.equal((await app.fetch(new Request('http://fixture/', { headers: { Host: 'evil@fixture' } }), env)).status, 421);
  assert.equal((await app.fetch(new Request('http://fixture/', { headers: { Origin: 'https://inspector.test' } }), env)).status, 200);
  assert.equal((await app.fetch(new Request('http://fixture/unknown'), env)).status, 404);
  assert.equal((await app.fetch(new Request('http://fixture/mcp'), env)).status, 405);
  assert.equal((await app.fetch(rpc('subscriptions/listen', {}), env)).status, 404);
  const response = await app.fetch(rpc('tools/call', { name: 'get_script', arguments: { type: 'lxc', slug: 'fixture', ['x'.repeat(30000)]: true } }), env);
  const body = await response.json();
  assert.ok(Buffer.byteLength(JSON.stringify(body.result)) <= RESULT_BUDGET);
  assert.equal(body.result.structuredContent.error.code, 'result_too_large');
  const malformed = new Request('http://fixture/mcp', { method: 'POST', headers: { 'Content-Type': 'application/json', Accept: 'application/json, text/event-stream' }, body: '{' });
  assert.equal((await app.fetch(malformed, env)).status, 400);
});

test('build_install_command rejects a zero-padded integer without emitting a command', async () => {
  const { app } = await fixture(detail => detail.variables.push({
    ...detail.variables[0], name: 'var_cpu', origin: 'framework',
    default: { kind: 'literal', value: '1', operator: ':-' }, domain: { kind: 'integer', min: 1 },
  }));
  const response = await app.fetch(rpc('tools/call', { name: 'build_install_command', arguments: {
    type: 'lxc', slug: 'fixture', values: { var_cpu: '08' }, mirror: 'github',
  } }), env);
  const { result } = await response.json();
  assert.equal(result.structuredContent.valid, false);
  assert.equal(result.structuredContent.command, null);
  const [{ code, variable, reason }] = result.structuredContent.errors;
  assert.deepEqual({ code, variable, reason }, { code: 'invalid_value', variable: 'var_cpu', reason: 'not_integer' });
});

test('digest-matching invalid descriptors cannot produce an install command', async t => {
  for (const [name, change] of Object.entries({
    nonArray: (detail: Detail) => { Object.assign(detail, { variables: {} }); },
    unknownDomain: (detail: Detail) => { Object.assign(detail.variables[0].domain, { kind: 'unknown' }); },
  })) await t.test(name, async () => {
    const { app } = await fixture(change);
    const response = await app.fetch(rpc('tools/call', { name: 'build_install_command', arguments: {
      type: 'lxc', slug: 'fixture', mirror: 'github', values: { var_lxc_git_repo: 'other/project' },
    } }), env);
    const { result } = await response.json();
    assert.equal(result.isError, true);
    assert.equal(result.structuredContent.error.code, 'upstream_unavailable');
    assert.equal(result.structuredContent.command, undefined);
  });
});

test('request admission rejects an over-limit stream before remaining reads or tool dispatch', async () => {
  let reads = 0, cancelled = false, dispatched = false;
  const app = createApp(async () => { dispatched = true; return new Response('', { status: 503 }); }, 128);
  const headers = { 'Content-Type': 'application/json', Accept: 'application/json, text/event-stream', 'MCP-Protocol-Version': '2025-11-25' };
  const encode = new TextEncoder();
  const stream = new ReadableStream<Uint8Array>({
    pull(controller) {
      if (++reads === 1) controller.enqueue(encode.encode(' '.repeat(64)));
      else if (reads === 2) controller.enqueue(encode.encode('é'.repeat(33)));
      else {
        controller.enqueue(encode.encode(JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'tools/call',
          params: { name: 'list_tags', arguments: {} } })));
        controller.close();
      }
    },
    cancel() { cancelled = true; },
  }, { highWaterMark: 0 });
  const request = new Request('http://fixture/mcp', { method: 'POST', headers, body: stream, duplex: 'half' } as RequestInit);
  assert.equal((await app.fetch(request, env)).status, 413);
  assert.equal(reads, 2);
  assert.equal(cancelled, true);
  assert.equal(dispatched, false);
  assert.equal((await app.fetch(rpc('subscriptions/listen', {}), env)).status, 404);
  assert.equal(dispatched, false);
  assert.equal((await app.fetch(rpc('tools/list'), env)).status, 200);
});

test('manifest outages leave legacy tool discovery available without admitting commands', async () => {
  const app = createApp(async () => new Response('', { status: 503 }));
  const list = await app.fetch(rpc('tools/list'), env);
  const tools = (await list.json()).result.tools;
  assert.equal(tools.find((tool: { name: string }) => tool.name === 'plan_deployment').inputSchema.properties.mirror.type, 'string');
  const plan = await app.fetch(rpc('tools/call', { name: 'plan_deployment', arguments: { type: 'lxc', slug: 'fixture', mirror: 'github', values: {} } }), env);
  assert.equal((await plan.json()).result.structuredContent.error.code, 'upstream_unavailable');
});

test('tool discovery advertises a bounded optional mirror without fetching a manifest', async () => {
  const { app, manifestCalls } = await fixture();
  const discovery = await app.fetch(rpc('tools/list'), env);
  const tools = (await discovery.json()).result.tools;
  assert.equal(manifestCalls(), 0);
  for (const name of ['build_install_command', 'plan_deployment']) {
    const { inputSchema } = tools.find((tool: { name: string }) => tool.name === name);
    assert.equal(inputSchema.properties.mirror.type, 'string');
    assert.equal(inputSchema.properties.mirror.minLength, 1);
    assert.equal(inputSchema.properties.mirror.maxLength, 64);
    assert.equal(inputSchema.properties.mirror.enum, undefined);
    assert.ok(!inputSchema.required.includes('mirror'));
  }
});

test('build_install_command validates mirrors against the requested revision', async t => {
  const { app, manifestCalls, revision, newerRevision, publishCodeberg } = await fixture();
  const cached = await app.fetch(rpc('tools/call', { name: 'list_tags', arguments: { revision } }), env);
  assert.equal((await cached.json()).result.structuredContent.revision, revision);
  assert.equal(manifestCalls(), 1);
  publishCodeberg();

  async function build(revision: string, mirror?: string) {
    const response = await app.fetch(rpc('tools/call', { name: 'build_install_command', arguments: {
      type: 'lxc', slug: 'fixture', values: {}, revision, mirror,
    } }), env);
    return (await response.json()).result;
  }
  await t.test('cached revision A rejects codeberg and lists github', async () => {
    const result = await build(revision, 'codeberg');
    assert.equal(result.isError, true);
    assert.equal(result.structuredContent?.error?.code, 'invalid_value');
    assert.match(result.structuredContent.error.message, /github/);
    assert.equal(result.structuredContent.command, undefined);
    assert.equal(manifestCalls(), 1);
  });
  await t.test('pinned revision B accepts codeberg despite the cached revision A', async () => {
    const result = await build(newerRevision, 'codeberg');
    assert.notEqual(result.isError, true, JSON.stringify(result));
    assert.equal(result.structuredContent.valid, true);
    assert.equal(result.structuredContent.revision, newerRevision);
    assert.match(result.structuredContent.command, /https:\/\/codeberg\.example\/main/);
    assert.equal(manifestCalls(), 2);
  });
  await t.test('omitting mirror uses github', async () => {
    const result = await build(newerRevision);
    assert.equal(result.structuredContent?.valid, true);
    assert.match(result.structuredContent.command, /https:\/\/public\.example\/main/);
  });
});
