import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { Client, StreamableHTTPClientTransport, SUPPORTED_PROTOCOL_VERSIONS } from '@modelcontextprotocol/client';
import { AjvJsonSchemaValidator } from '@modelcontextprotocol/client/validators/ajv';
import { contextSizes } from './context-sizes.mjs';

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
const validators = new Map();
const warningKinds = new Set();
const schemaChecks = new Map();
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
  if (response.structuredContent) {
    // The SDK skips output-schema validation for isError responses. Explicitly
    // validate those as well, using the freshly advertised SDK/Ajv contract.
    const tool = name.split(' ')[0];
    const checked = validators.get(tool)(response.structuredContent);
    assert.ok(checked.valid, checked.errorMessage);
    schemaChecks.set(tool, (schemaChecks.get(tool) ?? 0) + 1);
    if (tool === 'build_install_command') for (const warning of response.structuredContent.warnings ?? []) warningKinds.add(typeof warning === 'string' ? 'string' : warning.code);
  }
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
    validators.set(tool.name, new AjvJsonSchemaValidator().getValidator(tool.outputSchema));
  }
  const commandSchema = list.tools.find(t => t.name === 'build_install_command').outputSchema;
  assert.equal(list.tools.find(t => t.name === 'search_scripts').inputSchema.properties.limit.default, 10);
  assert.equal(list.tools.find(t => t.name === 'list_tags').inputSchema.properties.limit.default, 30);
  assert.equal(list.tools.find(t => t.name === 'get_script_variables').inputSchema.properties.scope.default, 'script');
  assert.equal(list.tools.find(t => t.name === 'build_install_command').inputSchema.properties.include_details.default, false);
  const warningSchema = commandSchema.properties.warnings.items;
  assert.ok(warningSchema.anyOf.some(s => s.type === 'string'));
  assert.ok(warningSchema.anyOf.some(s => s.type === 'object' && s.properties.variable && s.properties.default_value));
  const validateCommand = validators.get('build_install_command');
  assert.equal(validateCommand({ warnings: [false] }).valid, false);
  assert.equal(validateCommand({ warnings: [{ code: 'empty_uses_default', variable: 42, default_value: 'pin', message: 'wrong variable type' }] }).valid, false);
  const found = await ok('search_scripts', { query: 'jellyfin' });
  assert.equal(found.items[0].slug, 'jellyfin');
  await ok('search_scripts', { limit: 25 });
  await ok('list_tags', { limit: 100 });
  const media = await ok('search_scripts', { query: 'media server' });
  assert.equal(media.items.length, Math.min(media.total, 10));
  assert.ok(media.items.every(item => !('url' in item) && !('description' in item) && item.id && typeof item.snippet === 'string'));
  for (const item of media.items.filter(item => item.truncated)) {
    assert.match(item.snippet, / \[truncated\]$/);
    const follow = item.truncated.find(t => t.field === 'snippet').follow_up;
    const full = await ok(follow.tool, follow.args);
    assert.ok(full.description.length > item.snippet.length);
  }
  const tagsDefault = await ok('list_tags', {});
  assert.equal(tagsDefault.items.length, Math.min(tagsDefault.total, 30));
  await ok('get_script', identity);
  const descriptors = [], frameworkNames = []; let cursor;
  do {
    const variables = await ok('get_script_variables', { ...identity, ...(cursor ? { cursor } : {}) });
    descriptors.push(...variables.items); frameworkNames.push(...(variables.framework_names ?? [])); cursor = variables.next_cursor;
    assert.deepEqual([...new Set(variables.items.flatMap(v => v.rules ?? []))].sort(), variables.rules.map(r => r.id).sort());
  } while (cursor);
  for (const name of ['var_lxc_git_repo', 'var_lxc_git_tag', 'var_lxc_pinned_commit', 'var_cpu']) assert.ok(descriptors.some(v => v.name === name), name);
  const manifest = await (await fetch(`${artifactsBase}/agent/v1/manifest.json`)).json();
  const published = await (await fetch(`${artifactsBase}/agent/v1/${manifest.revision}/scripts/lxc/cops.json`)).json();
  assert.equal(descriptors.length, published.variables.filter(v => v.origin === 'script').length);
  assert.deepEqual(frameworkNames.sort(), published.variables.filter(v => v.origin === 'framework').map(v => v.name).sort());
  for (const v of descriptors) {
    const original = published.variables.find(p => p.name === v.name);
    assert.deepEqual(v.domain, original.domain);
    assert.deepEqual(v.default, { ...original.default, ...(!original.default.operator ? { empty_semantics: original.empty_semantics } : {}) });
    assert.equal(v.origin, undefined); assert.equal(v.evidence, undefined);
  }
  const evidence = await ok('get_script_variables', { ...identity, include_evidence: true });
  assert.ok(evidence.items.every(v => v.origin && v.evidence.length));
  const all = await ok('get_script_variables', { ...identity, scope: 'all' });
  assert.equal(all.items.length, published.variables.length);
  const framework = await ok('get_script_variables', { ...identity, scope: 'framework' });
  assert.equal(framework.items.length, frameworkNames.length);
  const targeted = await ok('get_script_variables', { ...identity, names: ['var_brg', 'var_cpu'] });
  assert.deepEqual(targeted.items.map(v => v.name), ['var_brg', 'var_cpu']);
  assert.equal((await ok('get_script_variables', { ...identity, names: [] })).items.length, 0);
  const unknownName = await call('get_script_variables', { ...identity, names: ['var_cpu', 'NEVER_ECHO_THIS'] });
  assert.equal(unknownName.structuredContent.error.code, 'unknown_variable');
  assert.ok(!JSON.stringify(unknownName).includes('NEVER_ECHO_THIS'));
  const firstPage = await ok('get_script_variables', { ...identity, limit: 1 });
  for (const selectors of [{ scope: 'all' }, { names: ['var_cpu'] }, { include_dynamic: true }, { include_evidence: true }]) {
    assert.equal((await call('get_script_variables', { ...identity, limit: 1, cursor: firstPage.next_cursor, ...selectors })).structuredContent.error.code, 'invalid_value');
  }
  for (const slug of ['jellyfin', 'odysseus', 'immich']) {
    const variables = await ok('get_script_variables', { type: 'lxc', slug });
    assert.equal(variables.next_cursor, null, `${slug}: ordinary variable set must fit one response`);
    assert.equal(variables.items.length, variables.total);
    console.log(JSON.stringify({ compact_variables: slug, count: variables.total, bytes: Buffer.byteLength(JSON.stringify(variables)) }));
  }
  await ok('get_script_variables', { ...identity, include_dynamic: true });
  const command = await ok('build_install_command', { ...identity, mirror: 'github', values: { var_lxc_git_tag: 'v3.6.0', var_cpu: '3' } });
  assert.equal(command.valid, true); assert.match(command.command, /var_cpu='3'/); assert.match(command.command, /var_lxc_git_tag='v3.6.0'/);
  assert.equal(command.effective_values, undefined); assert.equal(command.installer_pinned, undefined);
  assert.ok(command.warnings.some(w => typeof w === 'string' && /not downloads.*main/.test(w)));
  const detailedCommand = await ok('build_install_command', { ...identity, mirror: 'github', values: {}, include_details: true });
  assert.equal(detailedCommand.installer_pinned, false); assert.equal(detailedCommand.installer_tracking_ref, 'main');
  assert.ok(Object.hasOwn(detailedCommand.effective_values, 'var_brg'));
  assert.equal((await ok('build_install_command', { ...identity, mirror: 'github', values: { var_brg: 'vmbr1' } })).valid, true);
  for (const [values, code] of [[{ not_a_variable: 'x' }, 'unknown_variable'], [{ var_pw: 'NEVER_ECHO_THIS' }, 'sensitive_variable'], [{ var_cpu: '0' }, 'invalid_value']]) {
    const invalid = await ok('build_install_command', { ...identity, mirror: 'github', values });
    assert.equal(invalid.valid, false); assert.equal(invalid.command, null); assert.ok(invalid.errors.some(e => e.code === code));
    assert.ok(invalid.errors.every(e => e.guidance.includes('get_script_variables')));
    assert.ok(!JSON.stringify(invalid).includes('NEVER_ECHO_THIS'));
  }
  // Real published script, not a fixture: its nonempty :- commit shadows tags.
  const shadowed = await ok('build_install_command', { type: 'lxc', slug: 'odysseus', mirror: 'github', values: { var_lxc_git_tag: 'v1', var_lxc_pinned_commit: '' } });
  assert.ok(shadowed.errors.some(e => e.code === 'cannot_clear_default'));
  const omittedPin = await ok('build_install_command', { type: 'lxc', slug: 'odysseus', mirror: 'github', values: { var_lxc_git_branch: 'main' } });
  assert.ok(omittedPin.errors.some(e => e.code === 'shadowed_by_default' && e.blocking_variable === 'var_lxc_pinned_commit'));
  for (const slug of ['odysseus', 'strata', 'cops']) {
    const published = await (await fetch(`${artifactsBase}/agent/v1/${manifest.revision}/scripts/lxc/${slug}.json`)).json();
    const pin = published.variables.find(v => v.name === 'var_lxc_pinned_commit').default.value;
    const restored = await ok('build_install_command', { type: 'lxc', slug, mirror: 'github', values: { var_lxc_pinned_commit: '' }, include_details: true });
    assert.equal(restored.valid, true); assert.equal(restored.effective_values.var_lxc_pinned_commit, pin);
    assert.ok(!restored.command.includes(' var_lxc_pinned_commit='));
    assert.ok(restored.warnings.some(w => typeof w === 'object' && w.code === 'empty_uses_default' && w.variable === 'var_lxc_pinned_commit' && w.default_value === pin));
    console.log(JSON.stringify({ empty_default: slug, warning: restored.warnings.find(w => typeof w === 'object' && w.code === 'empty_uses_default') }));
  }
  const invalidAndEmpty = await ok('build_install_command', { ...identity, mirror: 'github', values: { var_cpu: '', var_ram: '100' } });
  assert.equal(invalidAndEmpty.valid, false);
  assert.ok(invalidAndEmpty.warnings.some(w => typeof w === 'object' && w.code === 'empty_uses_default' && w.variable === 'var_cpu' && w.default_value === published.cpu.toString()));
  await ok('build_install_command', { type: 'lxc', slug: 'odysseus', mirror: 'github', values: { var_lxc_pinned_commit: '93107c5', var_lxc_git_tag: 'v1', var_lxc_git_branch: 'main' } });
  const commandError = await call('build_install_command', { type: 'lxc', slug: 'not-a-real-script', mirror: 'github', values: {} });
  assert.equal(commandError.structuredContent.error.code, 'script_not_found');
  assert.ok((await call('build_install_command', { ...identity, mirror: 'github', values: {}, revision: '0000000000000000' })).isError);
  const oversizedCommand = measured('build_install_command', { probe: 'unknown variable of 30000 characters' },
    await client.callTool({ name: 'build_install_command', arguments: { ...identity, mirror: 'github', values: { ['x'.repeat(30000)]: 'value' } } }));
  assert.equal(oversizedCommand.structuredContent.error.code, 'result_too_large');
  const incompatible = await ok('build_install_command', { type: 'lxc', slug: 'jellyfin', mirror: 'github', values: { var_os: 'alpine', var_version: '3.22' } });
  assert.equal(incompatible.command, null);
  assert.ok(incompatible.errors.some(e => e.code === 'incompatible_os' && e.evidence.length));
  for (const variable of ['var_ram', 'var_disk']) {
    const invalid = await ok('build_install_command', { type: 'lxc', slug: 'jellyfin', mirror: 'github', values: { [variable]: '9'.repeat(33) }, include_details: true });
    assert.ok(invalid.errors.some(e => e.variable === variable && e.reason === 'above_maximum' && e.expected.bounds_scope.max));
    assert.equal(invalid.installer_tracking_ref, 'main'); assert.equal(invalid.installer_pinned, false);
  }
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
  const sourcePath = `/agent/v1/${manifest.revision}/${published.source.artifact_path}`;
  assert.equal(sourceUrl, manifest.site_url.replace(/\/+$/, '') + sourcePath);
  assert.ok(!sourceUrl.startsWith(artifactsBase), 'public provenance must not expose private fetch origin');
  assert.deepEqual(Buffer.from(text), Buffer.from(await (await fetch(artifactsBase + sourcePath)).arrayBuffer()));
  const missing = await call('get_script', { type: 'lxc', slug: 'not-a-real-script' });
  assert.equal(missing.structuredContent.error.code, 'script_not_found');
  const expired = await call('get_script', { ...identity, revision: '0000000000000000' });
  assert.equal(expired.structuredContent.error.code, 'revision_unavailable');
  assert.ok((await call('get_script', { ...identity, invented: true })).isError);
  assert.ok((await call('get_script', { type: 'addon', slug: 'cops' })).isError);
  for (const [name, args] of [
    ['search_scripts', { revision: '0000000000000000' }],
    ['list_tags', { cursor: 'invalid' }],
    ['get_script_variables', { ...identity, revision: '0000000000000000' }],
    ['get_script_source', { type: 'lxc', slug: 'not-a-real-script' }],
    ['get_script', { ...identity, field: '/variables/0/default/value' }],
    ['get_script', { ...identity, offset: 1 }]
  ]) assert.ok((await call(name, args)).isError);
  let description = '', descriptionOffset = 0;
  do {
    const chunk = await ok('get_script', { ...identity, field: '/description', offset: descriptionOffset, length: 10 });
    description += chunk.text; descriptionOffset = chunk.next_offset;
  } while (descriptionOffset !== null);
  assert.equal(description, published.description);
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
      if (method === 'tools/list') assert.deepEqual(rpc.result.tools.find(t => t.name === 'build_install_command').outputSchema.properties.warnings, commandSchema.properties.warnings);
      if (method === 'tools/call') measured(`search_scripts (${version})`, { query: 'jellyfin' }, rpc.result);
    }
    const args = { type: 'lxc', slug: 'odysseus', mirror: 'github', values: { var_lxc_pinned_commit: '' } };
    const response = await fetch(url, { method: 'POST', headers, body: JSON.stringify({ jsonrpc: '2.0', id: 5, method: 'tools/call', params: { name: 'build_install_command', arguments: args } }) });
    assert.equal(response.status, 200);
    const rpc = await response.json(); assert.ok(!rpc.error, JSON.stringify(rpc));
    measured('build_install_command', args, rpc.result);
    assert.ok(rpc.result.structuredContent.warnings.some(w => typeof w === 'object' && w.code === 'empty_uses_default' && w.default_value === '93107c5'));
    console.log(`${version}: initialize, ping, tools/list, tools/call all JSON, no session`);
  }
  await Promise.all(Array.from({ length: 6 }, () => ok('search_scripts', { query: 'cops' })));
  assert.ok(protocolVersions.has(modernRevision), `Current SDK revision not used: ${[...protocolVersions]}`);
  console.log(`Current SDK revision ${modernRevision}: JSON-only, no sessions`);
  assert.deepEqual([...warningKinds].sort(), ['empty_uses_default', 'selection_shadowed', 'string']);
  assert.equal(schemaChecks.size, 6);
  console.log(JSON.stringify({ output_schema_checks: Object.fromEntries(schemaChecks), warning_shapes: [...warningKinds].sort(), result: 'PASS' }));
  console.log(JSON.stringify({ context_sizes: await contextSizes(client, false, measured) }, null, 2));
  console.log(JSON.stringify({ tool_responses: sizes, maximum_bytes: Math.max(...sizes.map(v => v.bytes)), maximum_wire_bytes: Math.max(...wireSizes), result: 'PASS' }, null, 2));
} finally { await client.close(); }
