import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createApp } from '../src/index';
import { sha256, type Detail } from '../src/data';
import { RESULT_BUDGET } from '../src/results';
import { Client, StreamableHTTPClientTransport } from '@modelcontextprotocol/client';
import { AjvJsonSchemaValidator } from '@modelcontextprotocol/client/validators/ajv';

async function fixture(change: (detail: Detail) => void = () => {}) {
  const revision = '1234567890abcdef';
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
    [`${prefix}index.json`, JSON.stringify({ scripts: [detail] })], [`${prefix}tags.json`, JSON.stringify({ media: 1 })]]);
  const artifacts = await Promise.all([...files].map(async ([path, body]) => ({ path, sha256: await sha256(new TextEncoder().encode(body)) })));
  let dynamicCalls = 0;
  const fetcher: typeof fetch = async input => {
    const url = String(input);
    if (url.startsWith('https://api.github.com')) { dynamicCalls++; return Response.json([{ name: 'v1' }]); }
    const path = new URL(url).pathname.slice(1);
    if (path.endsWith('manifest.json')) return Response.json({ schema_version: 1, revision, artifacts, mirrors: { github: { url: 'https://public.example/main' } } });
    const bytes = files.get(path);
    return bytes === undefined ? new Response('', { status: 404 }) : new Response(bytes);
  };
  return { app: createApp(fetcher), source, dynamicCalls: () => dynamicCalls };
}
const env = { ARTIFACTS_BASE_URL: 'https://fixture', ALLOWED_HOSTS: 'fixture', ALLOWED_ORIGINS: 'https://inspector.test' };
function rpc(method: string, args?: unknown) {
  return new Request('http://fixture/mcp', { method: 'POST', headers: { 'Content-Type': 'application/json', Accept: 'application/json, text/event-stream', 'MCP-Protocol-Version': '2025-11-25' },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params: args }) });
}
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
test('SDK client validates all six schemas on compact/detail/error/truncation paths', async () => {
  const { app } = await fixture(detail => {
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
    }
    await call('get_script_source', identity);
    await call('get_script_source', { ...identity, offset: 999999 });
    for (const tool of tools) {
      const args = tool.name === 'build_install_command' ? { ...identity, mirror: 'github', values: {} }
        : ['search_scripts', 'list_tags'].includes(tool.name) ? {} : identity;
      const error = await call(tool.name, { ...args, revision: '0000000000000000' });
      assert.equal(error.isError, true); assert.equal((error.structuredContent!.error as { code: string }).code, 'revision_unavailable');
    }
    assert.equal((await call('get_script_variables', { ...identity, names: ['unknown'] })).isError, true);
    assert.equal((await call('get_script', { ...identity, field: '/variables/0/default' })).isError, true);
    assert.equal(checked.size, 6);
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
