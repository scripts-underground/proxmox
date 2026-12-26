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
async function pages(name, args) {
  const results = [], seen = new Set(); let cursor;
  do {
    const page = await ok(name, { ...args, ...(cursor ? { cursor } : {}) });
    results.push(page); cursor = page.next_cursor;
    if (cursor) { assert.ok(!seen.has(cursor), `${name}: repeated cursor`); seen.add(cursor); }
  } while (cursor);
  return results;
}
const identity = { type: 'lxc', slug: 'cops' };
try {
  await client.connect(transport);
  const list = await client.listTools();
  assert.deepEqual(list.tools.map(t => t.name).sort(), ['search_scripts', 'list_tags', 'get_script', 'get_script_variables', 'build_install_command', 'plan_deployment', 'get_script_source'].sort());
  for (const tool of list.tools) {
    assert.equal(tool.inputSchema.additionalProperties, false);
    assert.equal(tool.annotations.readOnlyHint, true); assert.equal(tool.annotations.idempotentHint, true);
    assert.ok(tool.outputSchema);
    validators.set(tool.name, new AjvJsonSchemaValidator().getValidator(tool.outputSchema));
  }
  const commandSchema = list.tools.find(t => t.name === 'build_install_command').outputSchema;
  const planSchema = list.tools.find(t => t.name === 'plan_deployment').outputSchema;
  for (const field of ['installer_tracking_ref', 'installer_pinned']) {
    assert.ok(Object.hasOwn(commandSchema.properties, field), field);
    assert.deepEqual(planSchema.properties[field], commandSchema.properties[field]);
  }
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
  const manifestResponse = await fetch(`${artifactsBase}/agent/v1/manifest.json`);
  assert.equal(manifestResponse.status, 200);
  const manifest = await manifestResponse.json();
  async function artifact(relative) {
    const path = `agent/v1/${manifest.revision}/${relative}`;
    const record = manifest.artifacts.find(a => a.path === path);
    assert.ok(record, `Unpublished artifact: ${path}`);
    const response = await fetch(`${artifactsBase}/${path}`); assert.equal(response.status, 200);
    const bytes = Buffer.from(await response.arrayBuffer());
    assert.equal(createHash('sha256').update(bytes).digest('hex'), record.sha256, path);
    return JSON.parse(bytes);
  }
  const catalogue = await artifact('index.json'), tagCounts = await artifact('tags.json');
  assert.equal(catalogue.scripts.length, manifest.counts.lxc);
  assert.equal(Object.keys(tagCounts).length, manifest.counts.tags);
  const details = new Map();
  async function detail(slug) {
    if (!details.has(slug)) details.set(slug, await artifact(`scripts/lxc/${slug}.json`));
    return details.get(slug);
  }
  const published = await detail(identity.slug);
  for (const name of ['build_install_command', 'plan_deployment']) {
    const { properties, required } = list.tools.find(t => t.name === name).inputSchema;
    assert.equal(properties.mirror.type, 'string');
    assert.equal(properties.mirror.enum, undefined);
    assert.ok(!required.includes('mirror'));
  }
  const mirrors = Object.keys(manifest.mirrors);
  assert.ok(mirrors.length, 'Published manifest must offer an install mirror');
  const mirror = mirrors[0];
  async function variables(args) {
    const original = await detail(args.slug);
    const expected = args.names ? [...new Set(args.names)].map(name => original.variables.find(v => v.name === name))
      : original.variables.filter(v => !args.scope || args.scope === 'script' ? v.origin === 'script' : args.scope === 'all' || v.origin === args.scope);
    const frameworkNames = args.names || (args.scope && args.scope !== 'script') ? [] : original.variables.filter(v => v.origin === 'framework').map(v => v.name);
    const results = await pages('get_script_variables', { ...args, revision: manifest.revision });
    for (const page of results) {
      assert.equal(page.total, expected.length);
      assert.equal(page.revision, manifest.revision);
      if (frameworkNames.length) assert.equal(page.framework_total, frameworkNames.length);
      assert.deepEqual(page.compatibility, args.include_evidence ? original.compatibility : undefined);
      assert.deepEqual([...new Set(page.items.flatMap(v => v.rules ?? []))].sort(), page.rules.map(r => r.id).sort());
      for (const v of page.items) {
        const source = expected.find(p => p.name === v.name); assert.ok(source, v.name);
        const { rules, ...descriptor } = v;
        assert.deepEqual(descriptor, { name: source.name, label: source.label, ...(source.help !== null ? { help: source.help } : {}),
          default: { ...source.default, ...(!source.default.operator ? { empty_semantics: source.empty_semantics } : {}) },
          domain: args.include_evidence ? source.domain : compactDomain(source.domain),
          ...(source.sensitive ? { sensitive: true } : {}), ...(args.include_evidence ? { origin: source.origin, evidence: source.evidence } : {}) });
        assert.deepEqual((rules ?? []).map(id => { const { id: _, ...rule } = page.rules.find(r => r.id === id); return rule; }), source.rules ?? []);
      }
    }
    const items = results.flatMap(page => page.items);
    assert.deepEqual(items.map(v => v.name), expected.map(v => v.name));
    assert.deepEqual(results.flatMap(page => page.framework_names ?? []), frameworkNames);
    return { items, total: expected.length, pages: results.length };
  }
  function compactDomain({ bounds_scope, ...domain }) {
    return domain;
  }
  function compactCompatibility(compatibility) {
    const { declared_target, package_managers, requirements } = withoutEvidence(compatibility);
    return { declared_target,
      package_managers: [...new Map(package_managers.map(fact => [JSON.stringify(fact), fact])).values()],
      requirements };
  }
  async function metadata(slug) {
    const source = await detail(slug), actual = await ok('get_script', { type: 'lxc', slug, revision: manifest.revision });
    const { variables, source: _, deployment, flags, compatibility, ...expected } = source;
    const trueFlags = Object.entries(flags).filter(([, value]) => value);
    assert.deepEqual(actual, { ...expected, deployment: compactDeployment(deployment),
      ...(trueFlags.length ? { flags: Object.fromEntries(trueFlags) } : {}),
      script_variable_names: variables.filter(v => v.origin === 'script').map(v => v.name),
      framework_variable_names: variables.filter(v => v.origin === 'framework').map(v => v.name),
      ...(compatibility ? { compatibility: compactCompatibility(compatibility) } : {}), revision: manifest.revision });
    if (source.deployment?.framework) await artifact(source.deployment.framework.artifact_path);
    return actual;
  }
  function compactDeployment(deployment) {
    if (!deployment) return { authored: { status: 'not_authored' } };
    const { reviewed_against, ...authored } = deployment.authored;
    return { authored, ...(deployment.observed ? { observed: deployment.observed } : {}), framework: deployment.framework,
      sections: Object.fromEntries(Object.entries(deployment.sections).map(([section, { total }]) => [section, { total }])),
      ...(deployment.conflicts?.length ? { conflicts: deployment.conflicts } : {}) };
  }
  const found = await ok('search_scripts', { query: 'jellyfin' });
  assert.equal(found.items[0].slug, 'jellyfin');
  assert.ok(found.items[0].matched.includes('title'));
  const cataloguePages = await pages('search_scripts', { limit: 25, revision: manifest.revision });
  for (const page of cataloguePages) assert.equal(page.total, catalogue.scripts.length);
  assert.deepEqual(cataloguePages.flatMap(page => page.items.map(v => v.slug)).sort(), catalogue.scripts.map(v => v.slug).sort());
  assert.ok(cataloguePages.every(page => page.items.every(item => item.matched.length === 0)), 'Tag filters/empty query are not word hits');
  const tagPages = await pages('list_tags', { limit: 100, revision: manifest.revision });
  for (const page of tagPages) assert.equal(page.total, Object.keys(tagCounts).length);
  assert.deepEqual(tagPages.flatMap(page => Object.entries(page.tags)), Object.keys(tagCounts).sort().map(tag => [tag, tagCounts[tag]]));
  const media = await ok('search_scripts', { query: 'media server' });
  assert.equal(media.items.length, Math.min(media.total, 10));
  for (const item of media.items) assert.deepEqual(Object.keys(item).sort(), ['matched', 'slug', 'snippet', 'tags', 'title']);
  for (const item of media.items.filter(item => item.snippet.endsWith(' [truncated]'))) {
    const full = await ok('get_script', { type: 'lxc', slug: item.slug, revision: media.revision });
    assert.equal(full.description, (await detail(item.slug)).description);
    assert.ok(full.description.length > item.snippet.length);
  }
  const tagsDefault = await ok('list_tags', {});
  assert.equal(tagsDefault.total, Object.keys(tagCounts).length);
  assert.deepEqual(Object.entries(tagsDefault.tags), Object.keys(tagCounts).sort().slice(0, 30).map(tag => [tag, tagCounts[tag]]));
  const tag = Object.keys(tagCounts).sort()[0];
  const tagged = await pages('search_scripts', { tags: [tag], revision: manifest.revision });
  for (const page of tagged) assert.equal(page.total, tagCounts[tag]);
  assert.deepEqual(tagged.flatMap(page => page.items.map(v => v.slug)).sort(), catalogue.scripts.filter(v => v.tags.includes(tag)).map(v => v.slug).sort());
  const prefix = tag.slice(0, 1).toUpperCase();
  const prefixed = await pages('list_tags', { prefix, revision: manifest.revision });
  const matchingTags = Object.keys(tagCounts).sort().filter(tag => tag.startsWith(prefix.toLowerCase()));
  for (const page of prefixed) assert.equal(page.total, matchingTags.length);
  assert.deepEqual(prefixed.flatMap(page => Object.entries(page.tags)), matchingTags.map(tag => [tag, tagCounts[tag]]));
  const script = await metadata(identity.slug);
  const descriptors = (await variables(identity)).items;
  for (const name of ['var_lxc_git_repo', 'var_lxc_git_tag', 'var_lxc_pinned_commit', 'var_cpu']) assert.ok(descriptors.some(v => v.name === name), name);
  assert.equal(descriptors.length, published.variables.filter(v => v.origin === 'script').length);
  for (const v of descriptors) {
    const original = published.variables.find(p => p.name === v.name);
    assert.deepEqual(v.domain, compactDomain(original.domain));
    assert.deepEqual(v.default, { ...original.default, ...(!original.default.operator ? { empty_semantics: original.empty_semantics } : {}) });
    assert.equal(v.origin, undefined); assert.equal(v.evidence, undefined);
  }
  const evidence = await variables({ ...identity, include_evidence: true });
  assert.ok(evidence.items.every(v => v.origin && v.evidence.length));
  const all = await variables({ ...identity, scope: 'all' });
  assert.equal(all.items.length, published.variables.length);
  const framework = await variables({ ...identity, scope: 'framework' });
  assert.equal(framework.items.length, published.variables.filter(v => v.origin === 'framework').length);
  const targeted = await variables({ ...identity, names: [
    script.framework_variable_names.find(name => name === 'var_brg'),
    script.script_variable_names.find(name => name === 'var_cpu'),
  ] });
  assert.deepEqual(targeted.items.map(v => v.name), ['var_brg', 'var_cpu']);
  assert.equal((await variables({ ...identity, names: [] })).items.length, 0);
  const onboot = published.variables.find(v => v.name === 'var_onboot');
  assert.ok(onboot, 'Published framework must describe var_onboot');
  const onbootValue = onboot.domain.values.find(value => value !== onboot.default.value);
  assert.ok(onbootValue !== undefined);
  const autostart = await ok('build_install_command', { ...identity, mirror, values: { [onboot.name]: onbootValue }, include_details: true });
  assert.equal(autostart.valid, true); assert.equal(autostart.effective_values[onboot.name], onbootValue);
  assert.ok(autostart.command.includes(`${onboot.name}='${onbootValue}'`));
  const unknownName = await call('get_script_variables', { ...identity, names: ['var_cpu', 'NEVER_ECHO_THIS'] });
  assert.equal(unknownName.structuredContent.error.code, 'unknown_variable');
  assert.ok(!JSON.stringify(unknownName).includes('NEVER_ECHO_THIS'));
  const firstPage = await ok('get_script_variables', { ...identity, limit: 1 });
  for (const selectors of [{ scope: 'all' }, { names: ['var_cpu'] }, { include_dynamic: true }, { include_evidence: true }]) {
    assert.equal((await call('get_script_variables', { ...identity, limit: 1, cursor: firstPage.next_cursor, ...selectors })).structuredContent.error.code, 'invalid_value');
  }
  for (const slug of ['jellyfin', 'odysseus', 'immich']) {
    await metadata(slug);
    const view = await variables({ type: 'lxc', slug });
    assert.equal(view.items.length, (await detail(slug)).variables.filter(v => v.origin === 'script').length);
    console.log(JSON.stringify({ compact_variables: slug, count: view.total, pages: view.pages }));
  }
  await ok('get_script_variables', { ...identity, include_dynamic: true });
  const cpu = published.variables.find(v => v.name === 'var_cpu');
  const cpuOverride = String(BigInt(cpu.default.value) < BigInt(cpu.domain.max) ? BigInt(cpu.default.value) + 1n : BigInt(cpu.default.value) - 1n);
  const tagOverride = `${published.variables.find(v => v.name === 'var_lxc_git_tag').default.value || 'v3.6.0'}-integration`;
  const command = await ok('build_install_command', { ...identity, mirror, values: { var_lxc_git_tag: tagOverride, var_cpu: cpuOverride } });
  assert.equal(command.valid, true); assert.ok(command.command.includes(`var_cpu='${cpuOverride}'`)); assert.ok(command.command.includes(`var_lxc_git_tag='${tagOverride}'`));
  assert.equal(command.effective_values, undefined);
  assert.equal(command.installer_tracking_ref, 'main'); assert.equal(command.installer_pinned, false);
  assert.equal(command.notices, undefined);
  assert.ok(command.warnings.some(w => typeof w === 'string' && /Git checkout:/.test(w)));
  const detailedCommand = await ok('build_install_command', { ...identity, mirror, values: {}, include_details: true });
  assert.ok(detailedCommand.notices.some(notice => /not downloads.*main/.test(notice)));
  assert.doesNotMatch(detailedCommand.command, / var_cpu=/);
  const github = await ok('build_install_command', { ...identity, mirror: 'github', values: {} });
  const catalogueResponse = await fetch(`${artifactsBase}/scripts.json`);
  assert.equal(catalogueResponse.status, 200);
  const siteEntry = (await catalogueResponse.json()).scripts.find(s => s.type === 'lxc' && s.slug === identity.slug);
  assert.equal(github.command, `mode='default' ${siteEntry.install.github}`);
  const siteResponse = await fetch(`${artifactsBase}${siteEntry.page}`);
  assert.equal(siteResponse.status, 200);
  const htmlCommand = (await siteResponse.text()).match(/<code class="install-code">([^<]*)<\/code>/)?.[1];
  const entities = { amp: '&', quot: '"', apos: "'", '#39': "'" };
  assert.equal(htmlCommand?.replace(/&(amp|quot|apos|#39);/g, (_, entity) => entities[entity]), siteEntry.install.github);
  assert.equal(detailedCommand.installer_pinned, false); assert.equal(detailedCommand.installer_tracking_ref, 'main');
  assert.ok(Object.hasOwn(detailedCommand.effective_values, 'var_brg'));
  assert.deepEqual(detailedCommand.effective_values, Object.fromEntries(published.variables.filter(v => !v.sensitive).map(v => [v.name, v.default.kind === 'literal' ? v.default.value : null])));
  const explicitDefault = await ok('build_install_command', { ...identity, mirror, values: { var_cpu: cpu.default.value } });
  assert.ok(explicitDefault.command.includes(` var_cpu='${cpu.default.value}' `));
  assert.equal((await ok('build_install_command', { ...identity, mirror, values: { var_brg: 'vmbr1' } })).valid, true);
  const storage = await ok('build_install_command', { type: 'lxc', slug: 'jellyfin', mirror, values: { var_container_storage: 'local.ssd' } });
  assert.equal(storage.valid, true, JSON.stringify(storage.errors));
  assert.match(storage.command, /(?:^| )var_container_storage='local\.ssd'(?: |$)/);
  console.log(JSON.stringify({ dotted_storage: storage.command }));
  const sensitiveName = published.variables.find(v => v.sensitive).name;
  for (const [values, code] of [[{ not_a_variable: 'x' }, 'unknown_variable'], [{ [sensitiveName]: 'NEVER_ECHO_THIS' }, 'sensitive_variable'], [{ var_cpu: String(BigInt(cpu.domain.min) - 1n) }, 'invalid_value']]) {
    const invalid = await ok('build_install_command', { ...identity, mirror, values });
    assert.equal(invalid.valid, false); assert.equal(invalid.command, null); assert.ok(invalid.errors.some(e => e.code === code));
    assert.equal(invalid.installer_tracking_ref, 'main'); assert.equal(invalid.installer_pinned, false);
    assert.equal(invalid.notices, undefined);
    assert.ok(invalid.errors.every(e => e.guidance.includes('get_script_variables')));
    assert.ok(!JSON.stringify(invalid).includes('NEVER_ECHO_THIS'));
  }
  // Real published script, not a fixture: its pin uses `-`, so an empty value drops it
  // and the tag counts. domain.test.ts covers a `:-` pin, which cannot be cleared.
  const cleared = await ok('build_install_command', { type: 'lxc', slug: 'odysseus', mirror, values: { var_lxc_git_tag: 'v1', var_lxc_pinned_commit: '' }, include_details: true });
  assert.equal(cleared.valid, true, JSON.stringify(cleared.errors));
  assert.equal(cleared.effective_values.var_lxc_pinned_commit, '');
  assert.deepEqual(cleared.effective_selection, { variable: 'var_lxc_git_tag', mode: 'tag', value: 'v1' });
  assert.ok(cleared.command.includes(" var_lxc_pinned_commit='' "));
  assert.ok(!cleared.warnings.some(w => typeof w === 'object' && w.code === 'empty_uses_default'));
  const omittedPin = await ok('build_install_command', { type: 'lxc', slug: 'odysseus', mirror, values: { var_lxc_git_branch: 'main' } });
  assert.ok(omittedPin.errors.some(e => e.code === 'shadowed_by_default' && e.blocking_variable === 'var_lxc_pinned_commit'));
  for (const slug of ['strata', 'cops']) {
    const published = await detail(slug);
    const pin = published.variables.find(v => v.name === 'var_lxc_pinned_commit').default.value;
    const restored = await ok('build_install_command', { type: 'lxc', slug, mirror, values: { var_lxc_pinned_commit: '' }, include_details: true });
    assert.equal(restored.valid, true); assert.equal(restored.effective_values.var_lxc_pinned_commit, pin);
    assert.ok(restored.command.includes(" var_lxc_pinned_commit='' "));
    assert.ok(restored.warnings.some(w => typeof w === 'object' && w.code === 'empty_uses_default' && w.variable === 'var_lxc_pinned_commit' && w.default_value === pin));
    console.log(JSON.stringify({ empty_default: slug, warning: restored.warnings.find(w => typeof w === 'object' && w.code === 'empty_uses_default') }));
  }
  const ram = published.variables.find(v => v.name === 'var_ram');
  const invalidAndEmpty = await ok('build_install_command', { ...identity, mirror, values: { var_cpu: '', var_ram: String(BigInt(ram.domain.min) - 1n) } });
  assert.equal(invalidAndEmpty.valid, false);
  assert.ok(invalidAndEmpty.warnings.some(w => typeof w === 'object' && w.code === 'empty_uses_default' && w.variable === 'var_cpu' && w.default_value === cpu.default.value));
  await ok('build_install_command', { type: 'lxc', slug: 'odysseus', mirror, values: { var_lxc_pinned_commit: 'abcdef0', var_lxc_git_tag: 'v1', var_lxc_git_branch: 'main' } });
  const commandError = await call('build_install_command', { type: 'lxc', slug: 'not-a-real-script', mirror, values: {} });
  assert.equal(commandError.structuredContent.error.code, 'script_not_found');
  assert.ok((await call('build_install_command', { ...identity, mirror, values: {}, revision: '0000000000000000' })).isError);
  const oversizedCommand = measured('build_install_command', { probe: 'oversized override key' },
    await client.callTool({ name: 'build_install_command', arguments: { ...identity, mirror, values: { ['x'.repeat(129)]: 'value' } } }));
  assert.equal(oversizedCommand.structuredContent.error.code, 'invalid_value');
  const incompatible = await ok('build_install_command', { type: 'lxc', slug: 'jellyfin', mirror, values: { var_os: 'alpine', var_version: '3.22' } });
  assert.equal(incompatible.command, null);
  assert.ok(incompatible.errors.some(e => e.code === 'incompatible_os' && e.evidence.length));
  const incompatiblePlan = await ok('plan_deployment', { type: 'lxc', slug: 'jellyfin', mirror, values: { var_os: 'alpine', var_version: '3.22' } });
  assert.equal(incompatiblePlan.valid, false); assert.equal(incompatiblePlan.command, null);
  assert.deepEqual(incompatiblePlan.errors, incompatible.errors);
  assert.equal(incompatiblePlan.installer_tracking_ref, 'main'); assert.equal(incompatiblePlan.installer_pinned, false);
  assert.equal(incompatiblePlan.notices, undefined);
  for (const variable of ['var_ram', 'var_disk']) {
    const domain = (await detail('jellyfin')).variables.find(v => v.name === variable).domain;
    const invalid = await ok('build_install_command', { type: 'lxc', slug: 'jellyfin', mirror, values: { [variable]: String(BigInt(domain.max) + 1n) }, include_details: true });
    assert.ok(invalid.errors.some(e => e.variable === variable && e.reason === 'above_maximum' && e.expected.bounds_scope.max));
    assert.equal(invalid.installer_tracking_ref, 'main'); assert.equal(invalid.installer_pinned, false);
  }
  const literal = "ssh-ed25519 AAAA agent's $(printf INJECTION) `printf BACKTICK`";
  for (const mirror of mirrors) {
    const quoted = await ok('build_install_command', { ...identity, mirror, values: { var_ssh_authorized_key: literal } });
    assert.equal(quoted.valid, true); assert.ok(quoted.command.includes("agent'\\''s $(printf INJECTION)"));
    const environment = execFileSync('bash', ['-c', `curl() { echo 'env -0'; }; export -f curl; ${quoted.command}`], { timeout: 5_000 }).toString().split('\0');
    assert.ok(environment.includes(`var_ssh_authorized_key=${literal}`));
    assert.ok(environment.includes('mode=default'));
    assert.ok(environment.includes(`REPO_BASE=${manifest.mirrors[mirror].url}`));
  }
  const disabledMirror = ['codeberg', 'disabled_fixture'].find(name => !mirrors.includes(name));
  for (const name of ['build_install_command', 'plan_deployment']) {
    const rejected = await call(name, { ...identity, mirror: disabledMirror, values: {}, revision: manifest.revision });
    assert.equal(rejected.isError, true, 'Disabled/unknown mirrors fail command validation');
    assert.deepEqual(rejected.structuredContent, { error: { code: 'invalid_value', message: `Unknown mirror. Valid mirrors: ${mirrors.toSorted().join(', ')}.` } });
  }
  function withoutEvidence(value) {
    if (Array.isArray(value)) return value.map(withoutEvidence);
    if (value && typeof value === 'object') return Object.fromEntries(Object.entries(value).filter(([key]) => key !== 'evidence').map(([key, child]) => [key, withoutEvidence(child)]));
    return value;
  }
  for (const slug of ['globnotes', 'cops', 'jellyfin']) {
    const original = await detail(slug);
    const inputs = { type: 'lxc', slug, mirror, values: { var_brg: 'backbone', var_onboot: '0' }, revision: manifest.revision };
    let defaultHostFacts;
    for (const include_details of [false, true]) {
      const plan = await ok('plan_deployment', { ...inputs, include_details });
      const command = await ok('build_install_command', { ...inputs, include_details });
      for (const key of ['valid', 'command', 'errors', 'warnings', 'revision', 'installer_tracking_ref', 'installer_pinned', 'execution_context', 'notices']) assert.deepEqual(plan[key], command[key]);
      assert.equal(plan.installer_tracking_ref, 'main'); assert.equal(plan.installer_pinned, false);
      if (include_details) {
        assert.deepEqual(plan.deployment, original.deployment ?? compactDeployment());
        assert.equal(plan.summary.slug, slug);
        assert.deepEqual(plan.compatibility, original.compatibility ?? null);
        assert.deepEqual(plan.script_variable_names, original.variables.filter(v => v.origin === 'script').map(v => v.name));
        assert.match(plan.values_semantics, /null is unresolved/);
      } else {
        for (const key of ['summary', 'script_variable_names', 'compatibility', 'deployment', 'values_semantics', 'notices', 'execution_context']) {
          assert.equal(Object.hasOwn(plan, key), false, key);
        }
      }
      assert.equal(plan.host_facts.status, 'unchecked');
      assert.deepEqual(plan.host_facts.items.find(f => f.id === 'bridge_exists'), {
        id: 'bridge_exists', target: { var_brg: 'backbone' }, requirement: 'Must exist and be a Linux/OVS bridge.',
      });
      assert.deepEqual(plan.host_facts.items.find(f => f.id === 'onboot_effect'), {
        id: 'onboot_effect', target: { var_onboot: '0' }, requirement: '1 autostarts on host boot; 0 does not. Install starts CT either way.',
      });
      for (const fact of plan.host_facts.items) assert.match(fact.requirement, /\S/, fact.id);
      if (include_details) assert.deepEqual(plan.host_facts, defaultHostFacts);
      else defaultHostFacts = plan.host_facts;
      const descriptorNames = [...plan.variables.items.map(v => v.name)];
      if (plan.variables.follow_up) {
        const follow = plan.variables.follow_up;
        descriptorNames.push(...(await pages(follow.tool, follow.args)).flatMap(page => page.items.map(v => v.name)));
      }
      const expected = original.variables.filter(v => !v.sensitive && (include_details || Object.hasOwn(inputs.values, v.name))).map(v => v.name);
      assert.deepEqual(descriptorNames, expected);
      if (slug === 'globnotes' && !include_details) console.log(JSON.stringify({ example_plan_deployment: plan, payload_bytes: Buffer.byteLength(JSON.stringify(plan)) }));
    }
    const secret = original.variables.find(v => v.sensitive);
    if (secret) {
      const rejected = await ok('plan_deployment', { ...inputs, values: { [secret.name]: 'NEVER_ECHO_THIS' }, include_details: true });
      assert.equal(rejected.valid, false); assert.ok(!JSON.stringify(rejected).includes('NEVER_ECHO_THIS'));
    }
    for (const section of ['effects', 'verification', 'persistence', 'framework']) for (const include_evidence of [false, true]) {
      const selected = section === 'framework' ? original.deployment?.framework : original.deployment?.sections[section];
      const results = await pages('get_script', { type: 'lxc', slug, section, include_evidence, limit: 2, revision: manifest.revision });
      const rows = results.flatMap(page => page.items);
      if (!selected) { assert.equal(rows.length, 0); assert.equal(results[0].authored_status, original.deployment?.authored.status ?? 'not_authored'); continue; }
      const source = await artifact(selected.artifact_path);
      const expected = section === 'framework' ? [...source.effects, ...Object.entries(source.helpers).map(([name, helper]) => ({ kind: 'helper', name, ...helper }))] : source.items;
      assert.deepEqual(rows, include_evidence ? expected : withoutEvidence(expected));
      for (const page of results) {
        assert.equal(page.total, expected.length);
        if (section === 'persistence') {
          assert.deepEqual(page.context.backup, include_evidence ? source.backup : withoutEvidence(source.backup));
          assert.deepEqual(page.context.cleanup, include_evidence ? source.cleanup : withoutEvidence(source.cleanup));
        }
      }
      const first = results[0];
      if (first.next_cursor) for (const changes of [{ include_evidence: !include_evidence }, { section: section === 'effects' ? 'framework' : 'effects' }]) {
        const rejected = await call('get_script', { type: 'lxc', slug, section, include_evidence, cursor: first.next_cursor, ...changes });
        assert.equal(rejected.structuredContent.error.code, 'invalid_value');
      }
    }
  }
  for (const [slug, option, tail] of [
    ['apache-couchdb', '--only-upgrade', '"${reinstall[@]}" couchdb'],
    ['bunkerweb', '--allow-downgrades', '"${reinstall[@]}" bunkerweb="${RELEASE}" nginx="${nginx_version}"']
  ]) {
    const results = await pages('get_script', { type: 'lxc', slug, section: 'effects', revision: manifest.revision });
    const fact = results.flatMap(page => page.items).find(row => row.hook === 'update_script' && row.command === 'apt' && row.args[2]?.value === option && row.args[3]?.value.startsWith('"${reinstall[@]}"'));
    assert.ok(fact, `Missing ${slug} update package fact`);
    assert.deepEqual(fact.args, ['install', '-y', option].map(value => ({ kind: 'literal', value })).concat({ kind: 'symbolic', value: tail, opaque: true }));
  }
  for (const invalid of [{ section: 'effects', field: '/title' }, { cursor: 'x' }, { section: 'effects', offset: 0 }, { include_evidence: true }]) assert.ok((await call('get_script', { ...identity, ...invalid })).isError);
  console.log('shell environment prefix: exact byte-for-byte values; no curl or installer executed');
  let text = '', offset = 0, digest, sourceUrl;
  do {
    const source = await ok('get_script_source', { ...identity, offset, length: 8000, revision: manifest.revision });
    text += source.text; offset = source.next_offset; digest = source.sha256; sourceUrl = source.source_url;
  } while (offset !== null);
  assert.equal(createHash('sha256').update(text).digest('hex'), digest);
  const sourcePath = `/agent/v1/${manifest.revision}/${published.source.artifact_path}`;
  assert.equal(digest, published.source.sha256);
  assert.equal(sourceUrl, manifest.site_url ? manifest.site_url.replace(/\/+$/, '') + sourcePath : null);
  if (sourceUrl) assert.ok(!sourceUrl.startsWith(artifactsBase), 'public provenance must not expose private fetch origin');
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
    const args = { type: 'lxc', slug: 'strata', mirror, values: { var_lxc_pinned_commit: '' } };
    const response = await fetch(url, { method: 'POST', headers, body: JSON.stringify({ jsonrpc: '2.0', id: 5, method: 'tools/call', params: { name: 'build_install_command', arguments: args } }) });
    assert.equal(response.status, 200);
    const rpc = await response.json(); assert.ok(!rpc.error, JSON.stringify(rpc));
    measured('build_install_command', args, rpc.result);
    const pin = (await detail('strata')).variables.find(v => v.name === 'var_lxc_pinned_commit').default.value;
    assert.ok(rpc.result.structuredContent.warnings.some(w => typeof w === 'object' && w.code === 'empty_uses_default' && w.default_value === pin));
    console.log(`${version}: initialize, ping, tools/list, tools/call all JSON, no session`);
  }
  await Promise.all(Array.from({ length: 6 }, () => ok('search_scripts', { query: 'cops' })));
  assert.ok(protocolVersions.has(modernRevision), `Current SDK revision not used: ${[...protocolVersions]}`);
  console.log(`Current SDK revision ${modernRevision}: JSON-only, no sessions`);
  assert.deepEqual([...warningKinds].sort(), ['empty_uses_default', 'selection_shadowed', 'string']);
  assert.equal(schemaChecks.size, 7);
  console.log(JSON.stringify({ output_schema_checks: Object.fromEntries(schemaChecks), warning_shapes: [...warningKinds].sort(), result: 'PASS' }));
  console.log(JSON.stringify({ context_sizes: await contextSizes(client, false, measured) }, null, 2));
  console.log(JSON.stringify({ tool_responses: sizes, maximum_bytes: Math.max(...sizes.map(v => v.bytes)), maximum_wire_bytes: Math.max(...wireSizes), result: 'PASS' }, null, 2));
} finally { await client.close(); }
