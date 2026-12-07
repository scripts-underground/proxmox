import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { Client, StreamableHTTPClientTransport, SUPPORTED_PROTOCOL_VERSIONS } from '@modelcontextprotocol/client';

const url = new URL(process.argv[2] ?? 'http://127.0.0.1:9876/mcp');
const artifactsBase = process.env.ARTIFACTS_BASE_URL ?? 'http://127.0.0.1:8000';
const sizes = [];
const modernRevision = '2026-07-28';
const client = new Client({ name: 'proxmox-mcp-integration', version: '1.0.0' }, {
  supportedProtocolVersions: [modernRevision, ...SUPPORTED_PROTOCOL_VERSIONS],
  versionNegotiation: { mode: { pin: modernRevision } }
});
const protocolVersions = new Set();
let wireSampleRecorded = false;
const wireSizes = [];
const transport = new StreamableHTTPClientTransport(url, { fetch: async (input, init) => {
  const headers = new Headers(init?.headers ?? (input instanceof Request ? input.headers : undefined));
  const version = headers.get('MCP-Protocol-Version');
  if (version) protocolVersions.add(version);
  const response = await fetch(input, init);
  if (response.ok && response.status !== 202) assert.match(response.headers.get('content-type') ?? '', /application\/json/);
  assert.equal(response.headers.get('mcp-session-id'), null);
  const requestBody = typeof init?.body === 'string' ? JSON.parse(init.body) : undefined;
  if (requestBody?.method === 'tools/call' && response.ok) {
    const rpc = await response.clone().json();
    const bytes = Buffer.byteLength(JSON.stringify(rpc.result));
    wireSizes.push(bytes);
    assert.ok(bytes <= 24 * 1024, 'Wire tool result exceeds budget');
    if (!wireSampleRecorded) {
      console.log(JSON.stringify({ wire_result_keys: Object.keys(rpc.result), wire_meta: rpc.result._meta }));
      wireSampleRecorded = true;
    }
  }
  return response;
} });
function measured(name, args, response) {
  const bytes = Buffer.byteLength(JSON.stringify(response));
  assert.ok(bytes <= 24 * 1024, `${name}: ${bytes} bytes`);
  sizes.push({ tool: name, args, bytes });
  if (response.structuredContent) assert.deepEqual(JSON.parse(response.content[0].text), response.structuredContent);
  return response;
}
async function call(name, args) {
  return measured(name, args, await client.callTool({ name, arguments: args }));
}
async function ok(name, args) {
  const response = await call(name, args);
  assert.ok(!response.isError, JSON.stringify(response));
  return response.structuredContent;
}
const identity = { type: 'lxc', slug: 'cops' };
try {
  await client.connect(transport);
  const list = await client.listTools();
  assert.deepEqual(list.tools.map(t => t.name).sort(), ['search_scripts', 'list_tags', 'get_script', 'get_script_variables', 'build_install_command', 'get_script_source'].sort());
  for (const tool of list.tools) {
    assert.equal(tool.inputSchema.additionalProperties, false);
    assert.equal(tool.annotations.readOnlyHint, true); assert.equal(tool.annotations.idempotentHint, true);
    assert.ok(tool.outputSchema);
  }
  const found = await ok('search_scripts', { query: 'jellyfin' });
  assert.equal(found.items[0].slug, 'jellyfin');
  await ok('search_scripts', { limit: 25 });
  await ok('list_tags', { limit: 100 });
  await ok('get_script', identity);
  const descriptors = []; let cursor;
  do {
    const variables = await ok('get_script_variables', { ...identity, ...(cursor ? { cursor } : {}) });
    descriptors.push(...variables.items); cursor = variables.next_cursor;
  } while (cursor);
  for (const name of ['var_lxc_git_repo', 'var_lxc_git_tag', 'var_lxc_pinned_commit', 'var_cpu']) assert.ok(descriptors.some(v => v.name === name), name);
  const manifest = await (await fetch(`${artifactsBase}/agent/v1/manifest.json`)).json();
  const published = await (await fetch(`${artifactsBase}/agent/v1/${manifest.revision}/scripts/lxc/cops.json`)).json();
  assert.deepEqual(descriptors, published.variables, 'unchanged Phase B descriptors across pages');
  await ok('get_script_variables', { ...identity, include_dynamic: true });
  const command = await ok('build_install_command', { ...identity, mirror: 'github', values: { var_lxc_git_tag: 'v3.6.0', var_cpu: '3' } });
  assert.equal(command.valid, true); assert.match(command.command, /var_cpu='3'/); assert.match(command.command, /var_lxc_git_tag='v3.6.0'/);
  for (const [values, code] of [[{ not_a_variable: 'x' }, 'unknown_variable'], [{ var_pw: 'NEVER_ECHO_THIS' }, 'sensitive_variable'], [{ var_cpu: '0' }, 'invalid_value']]) {
    const invalid = await ok('build_install_command', { ...identity, mirror: 'github', values });
    assert.equal(invalid.valid, false); assert.equal(invalid.command, null); assert.ok(invalid.errors.some(e => e.code === code));
    assert.ok(!JSON.stringify(invalid).includes('NEVER_ECHO_THIS'));
  }
  // Real published script, not a fixture: its nonempty :- commit shadows tags.
  const shadowed = await ok('build_install_command', { type: 'lxc', slug: 'odysseus', mirror: 'github', values: { var_lxc_git_tag: 'v1', var_lxc_pinned_commit: '' } });
  assert.ok(shadowed.errors.some(e => e.code === 'cannot_clear_default'));
  const literal = "ssh-ed25519 AAAA agent's $(printf INJECTION) `printf BACKTICK`";
  const quoted = await ok('build_install_command', { ...identity, mirror: 'github', values: { var_ssh_authorized_key: literal } });
  assert.equal(quoted.valid, true); assert.ok(quoted.command.includes("agent'\\''s $(printf INJECTION)"));
  const prefix = quoted.command.slice(0, quoted.command.lastIndexOf(' bash -c '));
  const environment = execFileSync('bash', ['-c', `${prefix} env -0`]).toString().split('\0');
  assert.ok(environment.includes(`var_ssh_authorized_key=${literal}`));
  assert.ok(environment.includes('mode=default'));
  assert.ok(environment.includes(`REPO_BASE=${manifest.mirrors.github.url}`));
  if (!Object.hasOwn(manifest.mirrors, 'codeberg')) {
    const disabled = await call('build_install_command', { ...identity, mirror: 'codeberg', values: {} });
    assert.ok(disabled.isError);
    assert.equal(disabled.structuredContent.error.code, 'upstream_unavailable');
  }
  console.log('shell environment prefix: exact byte-for-byte values; no curl or installer executed');
  let text = '', offset = 0, digest, sourceUrl;
  do {
    const source = await ok('get_script_source', { ...identity, offset, length: 8000, revision: manifest.revision });
    text += source.text; offset = source.next_offset; digest = source.sha256; sourceUrl = source.source_url;
  } while (offset !== null);
  assert.equal(createHash('sha256').update(text).digest('hex'), digest);
  assert.deepEqual(Buffer.from(text), Buffer.from(await (await fetch(sourceUrl)).arrayBuffer()));
  const missing = await call('get_script', { type: 'lxc', slug: 'not-a-real-script' });
  assert.equal(missing.structuredContent.error.code, 'script_not_found');
  const expired = await call('get_script', { ...identity, revision: '0000000000000000' });
  assert.equal(expired.structuredContent.error.code, 'revision_unavailable');
  assert.ok((await call('get_script', { ...identity, invented: true })).isError);
  assert.ok((await call('get_script', { type: 'addon', slug: 'cops' })).isError);
  const oversized = measured('get_script', { probe: 'unknown property name of 30000 characters' },
    await client.callTool({ name: 'get_script', arguments: { ...identity, ['x'.repeat(30000)]: true } }));
  assert.equal(oversized.structuredContent.error.code, 'result_too_large');
  const forbidden = await fetch(url, { method: 'POST', headers: { Origin: 'https://evil.test' }, body: '{}' });
  assert.equal(forbidden.status, 403);
  for (const method of ['GET', 'DELETE']) {
    const response = await fetch(url, { method }); assert.equal(response.status, 405); assert.equal(response.headers.get('allow'), 'POST');
  }
  // Node fetch/Undici does not transmit a user-supplied Host override here.
  const wrongHost = execFileSync('curl', ['-s', '-o', '/dev/null', '-w', '%{http_code}', '-H', 'Host: evil.test', '-H', 'Content-Type: application/json', '--data', '{}', url.href]).toString();
  assert.equal(wrongHost, '421');
  for (const version of ['2025-06-18', '2025-11-25']) {
    const headers = { 'Content-Type': 'application/json', Accept: 'application/json, text/event-stream', 'MCP-Protocol-Version': version };
    for (const [id, method, params] of [[1, 'initialize', { protocolVersion: version, capabilities: {}, clientInfo: { name: 'legacy-proof', version: '1' } }], [2, 'ping', {}], [3, 'tools/list', {}], [4, 'tools/call', { name: 'search_scripts', arguments: { query: 'jellyfin' } }]]) {
      const response = await fetch(url, { method: 'POST', headers, body: JSON.stringify({ jsonrpc: '2.0', id, method, params }) });
      assert.equal(response.status, 200); assert.match(response.headers.get('content-type'), /application\/json/); assert.equal(response.headers.get('mcp-session-id'), null);
      const rpc = await response.json(); assert.ok(!rpc.error, JSON.stringify(rpc));
      if (method === 'initialize') { assert.equal(rpc.result.protocolVersion, version); assert.equal(rpc.result.capabilities.tools.listChanged, false); }
      if (method === 'tools/call') measured(`search_scripts (${version})`, { query: 'jellyfin' }, rpc.result);
    }
    console.log(`${version}: initialize, ping, tools/list, tools/call all JSON, no session`);
  }
  await Promise.all(Array.from({ length: 6 }, () => ok('search_scripts', { query: 'cops' })));
  assert.ok(protocolVersions.has(modernRevision), `Current SDK revision not used: ${[...protocolVersions]}`);
  console.log(`Current SDK revision ${modernRevision}: JSON-only, no sessions`);
  console.log(JSON.stringify({ tool_responses: sizes, maximum_bytes: Math.max(...sizes.map(v => v.bytes)), maximum_wire_bytes: Math.max(...wireSizes), result: 'PASS' }, null, 2));
} finally { await client.close(); }
