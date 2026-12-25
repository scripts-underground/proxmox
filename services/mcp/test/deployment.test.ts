import { test } from 'node:test';
import assert from 'node:assert/strict';
import { Client, StreamableHTTPClientTransport } from '@modelcontextprotocol/client';
import { AjvJsonSchemaValidator } from '@modelcontextprotocol/client/validators/ajv';
import { createApp } from '../src/index';
import { Artifacts, sha256, type Detail, type Descriptor, type Manifest, type JsonObject } from '../src/data';
import { Queries } from '../src/queries';
import { GitRefs } from '../src/git-refs';
import { deploymentPlan } from '../src/deployment';
import { buildCommand } from '../src/command';
import { resultSize, RESULT_BUDGET } from '../src/results';
import { prepareSearch, runSearch } from '../src/search';

const variable = (name: string, value: string | null, origin: Descriptor['origin'] = 'framework'): Descriptor => ({ name, origin, label: name, help: null, sensitive: false,
  default: value === null ? { kind: 'host_derived' } : { kind: 'literal', value, operator: ':-' },
  empty_semantics: 'uses_default', domain: { kind: 'string' }, evidence: [{ file: 'fixture', line: 1 }] });
async function fixture(change: (detail: Detail) => void = () => {}) {
  const revision = '1234567890abcdef';
  const sectionRef = (section: string) => ({ artifact_path: `deployment/lxc/fixture/${section}.json`, total: 30 });
  const detail: Detail = { schema_version: 1, type: 'lxc', slug: 'fixture', id: 'lxc/fixture', title: 'Fixture', description: 'A notes app', tags: ['notes'], cpu: 2, ram: 2048, disk: 8, port: 80,
    flags: {}, url: 'https://example/lxc/fixture', notes_markdown: 'Read this note', execution_context: 'run as root on the Proxmox host', links: { repo: null, site: null },
    variables: [variable('var_brg', 'vmbr0'), variable('var_ctid', null), variable('var_container_storage', ''), variable('var_template_storage', ''), variable('var_os', 'debian', 'script'),
      variable('var_version', '13', 'script'), variable('var_cpu', '2', 'script'), variable('var_ram', '2048', 'script'), variable('var_disk', '8', 'script'), variable('var_onboot', '1'),
      variable('var_expression', null, 'script'), { ...variable('var_pw', ''), sensitive: true }],
    compatibility: { declared_target: { os: 'debian', version: '13' }, package_managers: [{ manager: 'apt', command: 'apt', hook: 'install_script', evidence: [{ file: 'fixture', line: 1 }] }], requirements: [] },
    deployment: { authored: { status: 'current', warnings: ['Source review, not execution.'] }, observed: { status: 'partial', counts: { package_command: 30 } },
      conflicts: [], framework: { artifact_path: 'framework/lxc.json' }, sections: { effects: sectionRef('effects'), verification: sectionRef('verification'), persistence: sectionRef('persistence') } },
    source: { path: 'scripts/lxc/fixture.sh', artifact_path: 'source/lxc/fixture.sh', sha256: 'a'.repeat(64) } };
  detail.variables.find(v => v.name === 'var_expression')!.default = { kind: 'expression', value: '$(never-execute)' };
  change(detail);
  const longText = '\u00e9\ud83d\ude80\\"\n'.repeat(100);
  const sectionItems = {
    effects: { kind: 'install', context: 'guest', phase: 'install', hook: 'install_script', condition: 'always', summary: longText },
    verification: { kind: 'service_status', context: 'guest', intent: 'read_only', manager: 'systemd', unit: 'app.service', condition: longText, expected: { active: 'active' } },
    persistence: { path: { default: '/var/lib/app' }, role: 'essential', backup: 'required', contents: longText },
  };
  const sections = Object.fromEntries(Object.entries(sectionItems).map(([section, item]) => [section, {
    schema_version: 1, section, authored_status: 'current', unknowns: ['Not a complete inventory.'],
    ...(section === 'effects' ? { coverage: { status: 'partial', opacity: [], basis: 'AST', kinds: [], unexpanded_helpers: [] } } : {}),
    ...(section === 'persistence' ? { backup: { include: ['root-0'], consistency: 'Stop service only with separate permission.', additional: 'None', evidence: ['context'] },
      cleanup: { automatic: false, preserve: ['root-0'], guidance: 'Preserve state', evidence: ['context'] } } : {}),
    items: Array.from({ length: 30 }, (_, i) => ({ id: `root-${i}`, ...item, evidence: [`ref-${i}`], origin: 'authored' })),
    evidence: Object.fromEntries(['context', ...Array.from({ length: 30 }, (_, i) => `ref-${i}`)].map(id => [id, [{ file: 'fixture', start_line: 1, end_line: 2, review_status: 'current' }]]))
  }]));
  const framework = { schema_version: 1, type: 'lxc', execution_context: 'run as root on the Proxmox host', review_status: 'needs_review',
    coverage: { status: 'partial', opacity: [] }, install_sequence: ['install_script'],
    onboot: { input: 'var_onboot', default: '1', option_expression: '$ONBOOT', summary: 'Default autostart', evidence: [{ file: 'fixture', line: 1 }] },
    effects: [{ id: 'create', context: 'host', phase: 'install', condition: 'always', summary: 'Create CT', evidence: [{ file: 'fixture', line: 1 }] }],
    helpers: { setup_nodejs: { summary: 'Node helper', inputs: [], evidence: [{ file: 'fixture', line: 2 }] } }, source_hashes: { fixture: 'b'.repeat(64) } };
  const files = new Map([['scripts/lxc/fixture.json', JSON.stringify(detail)], ['framework/lxc.json', JSON.stringify(framework)],
    ...Object.entries(sections).map(([name, doc]): [string, string] => [`deployment/lxc/fixture/${name}.json`, JSON.stringify(doc)])]);
  const manifest: Manifest = { schema_version: 1, revision, generated_at: '2026-11-14T00:00:00Z', counts: { scripts: 1, lxc: 1, tags: 1 }, mirrors: { enabled_fixture: { url: 'https://example/main' } }, artifacts: await Promise.all([...files].map(async ([path, text]) => ({ path: `agent/v1/${revision}/${path}`, sha256: await sha256(new TextEncoder().encode(text)) }))) };
  const fetcher: typeof fetch = async input => {
    const path = new URL(String(input)).pathname;
    if (path.endsWith('manifest.json')) return Response.json(manifest);
    const bytes = files.get(path.slice(`/agent/v1/${revision}/`.length));
    return new Response(bytes, { status: bytes === undefined ? 404 : 200 });
  };
  return { detail, manifest, sections, framework, queries: new Queries(new Artifacts('https://fixture', fetcher), new GitRefs()), app: createApp(fetcher) };
}

test('search computes compact field provenance in the matching pass without changing ranking', () => {
  const entry = { id: 'lxc/test', slug: 'test', title: 'Test', description: 'Notes here', tags: ['documents-notes'] };
  const index = prepareSearch([entry]);
  assert.deepEqual(runSearch(index, 'note').hits[0].matched, ['tags', 'description']);
  assert.deepEqual(runSearch(index, '', ['documents-notes']).hits[0].matched, []);
  assert.deepEqual(runSearch(index, 'test notes').hits[0].matched, ['title', 'slug', 'tags', 'description']);
});
test('plan and command share all validation; no secret value can enter any plan projection', async () => {
  const { detail, manifest } = await fixture();
  for (const values of [{}, { var_brg: 'backbone', var_ctid: '903' }, { var_pw: 'NEVER_ECHO_THIS' }, { unknown: 'NEVER_ECHO_THIS' }, { var_os: 'alpine' }, { var_brg: '' }] as Record<string, string>[]) {
    for (const include of [false, true]) {
      const plan = deploymentPlan(detail, manifest, 'enabled_fixture', values, include);
      const command = buildCommand(detail, manifest, 'enabled_fixture', values, include);
      for (const key of ['command', 'valid', 'errors', 'warnings', 'revision', 'notices', 'execution_context'] as const) assert.deepEqual(plan[key], command[key]);
      assert.ok(!JSON.stringify(plan).includes('NEVER_ECHO_THIS'));
      assert.ok(resultSize(plan) <= RESULT_BUDGET);
    }
  }
  const plan = deploymentPlan(detail, manifest, 'enabled_fixture', { var_brg: 'backbone', var_ctid: '903', var_onboot: '0' });
  assert.deepEqual(plan.variables.items.map(v => v.name), ['var_brg', 'var_ctid', 'var_onboot']);
  assert.deepEqual(plan.host_facts.items.find(f => f.id === 'bridge_exists')!.target, { var_brg: 'backbone' });
  assert.equal(plan.host_facts.status, 'unchecked');
  assert.deepEqual(plan.host_facts.items.find(f => f.id === 'onboot_effect')!.target, { var_onboot: '0' });
  assert.deepEqual(plan.unresolved, { host_derived: ['var_container_storage', 'var_template_storage'], expression: ['var_expression'] });
  for (const key of ['summary', 'script_variable_names', 'compatibility', 'deployment', 'values_semantics', 'notices', 'execution_context']) {
    assert.equal(Object.hasOwn(plan, key), false, key);
  }
  const detailed = deploymentPlan(detail, manifest, 'enabled_fixture', {}, true);
  assert.deepEqual(detailed.summary, { slug: detail.slug, title: detail.title, snippet: detail.description });
  assert.deepEqual(detailed.compatibility, detail.compatibility);
  assert.deepEqual(detailed.deployment, detail.deployment);
  assert.deepEqual(detailed.script_variable_names, detail.variables.filter(v => v.origin === 'script').map(v => v.name));
  assert.ok(!detailed.script_variable_names!.includes('var_onboot'));
  assert.match(detailed.values_semantics!, /null is unresolved/);
  assert.ok(detailed.notices?.some(notice => /Host\/expression defaults are unresolved/.test(notice)));
  assert.equal(detailed.execution_context, detail.execution_context);
  delete detail.deployment;
  assert.deepEqual(deploymentPlan(detail, manifest, 'enabled_fixture', {}, true).deployment, { authored: { status: 'not_authored' } });
  assert.throws(() => deploymentPlan(detail, manifest, 'codeberg', {}), { code: 'invalid_value', message: /enabled_fixture/ });
});
test('host facts preserve IDs and targets, with full requirements on request', async () => {
  const { detail, manifest } = await fixture(detail => {
    detail.compatibility!.requirements.push(
      { kind: 'arch', architecture: 'amd64', message: 'Requires an AMD64 host.', evidence: [] },
      { kind: 'libc', message: 'Requires glibc.', evidence: [] },
    );
  });
  const normal = deploymentPlan(detail, manifest, 'enabled_fixture', {});
  const detailed = deploymentPlan(detail, manifest, 'enabled_fixture', {}, true);
  const compact = {
    bridge_exists: undefined,
    rootdir_storage: undefined,
    template_storage: 'Fallback can change placement.',
    ctid_available: 'Not reserved; an occupied ID may be replaced.',
    template_available: undefined,
    free_resources: undefined,
    onboot_effect: 'Install starts the CT either way.',
    arch: 'Requires an AMD64 host.',
    libc: 'Requires glibc.',
  };
  const full = {
    ...compact,
    bridge_exists: 'Must exist and be a Linux/OVS bridge.',
    rootdir_storage: 'Active node storage supporting rootdir.',
    template_storage: 'Active node storage supporting vztmpl; fallback can change placement.',
    ctid_available: 'ID/configs/volumes free just before install; not reserved; occupied ID may be replaced.',
    template_available: 'OS/version/host-architecture template usable or downloadable to template storage; record archive.',
    free_resources: 'Free CPU/RAM/root disk plus template download/staging space.',
    onboot_effect: '1 autostarts on host boot; 0 does not. Install starts CT either way.',
  };
  for (const [plan, expected] of [[normal, compact], [detailed, full]] as const) {
    assert.deepEqual(Object.fromEntries(plan.host_facts.items.map(({ id, requirement }) => [id, requirement])), expected);
    for (const item of plan.host_facts.items) assert.equal(Object.hasOwn(item, 'requirement'), item.requirement !== undefined);
    assert.deepEqual(plan.warnings, ['Requires an AMD64 host.', 'Requires glibc.']);
  }
  const targets = (plan: typeof normal) => plan.host_facts.items.map(({ id, target }) => ({ id, target }));
  assert.deepEqual(targets(normal), targets(detailed));
});

test('compact plans keep Git selections when present', async () => {
  const { detail, manifest } = await fixture(detail => {
    detail.variables.push(variable('var_lxc_git_tag', '', 'script'));
  });
  const plan = deploymentPlan(detail, manifest, 'enabled_fixture', { var_lxc_git_tag: 'v1' });
  const expected = { mode: 'tag', variable: 'var_lxc_git_tag', value: 'v1' };
  assert.deepEqual(plan.requested_selection, expected);
  assert.deepEqual(plan.effective_selection, expected);
  assert.deepEqual(plan.warnings, ['Git checkout: tag v1.']);
});

test('detailed plan summaries keep title and snippet recovery', async () => {
  const { detail, manifest, queries } = await fixture(detail => {
    detail.title = '\u00e9'.repeat(9000);
    detail.description = 'A notes app. '.repeat(20);
  });
  const plan = deploymentPlan(detail, manifest, 'enabled_fixture', {}, true);
  assert.ok(resultSize(plan) <= RESULT_BUDGET);
  assert.match(plan.summary!.title, / \[truncated\]$/);
  const title = plan.truncated?.find(mark => mark.field === 'summary/title')?.follow_up;
  assert.ok(title);
  let offset: number | null = 0, restored = '';
  do {
    const chunk = await queries.script({ ...title.args as { slug: string; revision: string; field: string }, offset });
    assert.ok('text' in chunk);
    restored += chunk.text;
    offset = chunk.next_offset;
  } while (offset !== null);
  assert.equal(restored, detail.title);
  assert.match(plan.summary!.snippet, / \[truncated\]$/);
  assert.deepEqual(plan.summary!.truncated?.[0].follow_up, {
    tool: 'get_script', args: { type: 'lxc', slug: detail.slug, revision: manifest.revision },
  });
});
test('plan emits explicit default-equal values and marks unrequested defaults as not emitted', async () => {
  const { detail, manifest } = await fixture();
  const values = { var_cpu: '2' };
  const plan = deploymentPlan(detail, manifest, 'enabled_fixture', values, true);
  assert.ok(plan.command);
  assert.equal(plan.command, buildCommand(detail, manifest, 'enabled_fixture', values).command);
  assert.match(plan.command, / var_cpu='2' /);
  assert.doesNotMatch(plan.command, / var_ram=/);
  assert.deepEqual(plan.values.find(v => v.name === 'var_cpu'), { name: 'var_cpu', requested: '2', effective: '2', emitted: true });
  assert.deepEqual(plan.values.find(v => v.name === 'var_ram'), { name: 'var_ram', effective: '2048', emitted: false });
});

test('plan descriptors have exact lossless continuation and page-local rules under the budget', async () => {
  const { detail, manifest, queries } = await fixture(detail => {
    for (let i = 0; i < 60; i++) detail.variables.push({ ...variable(`var_extra_${i}`, ''), domain: { kind: 'string', pattern: '^x$', suggestions: ['x'.repeat(500)] }, rules: [{ kind: `rule_${i}`, message: 'Keep intact' }] });
  });
  const values = Object.fromEntries(detail.variables.filter(v => v.name.startsWith('var_extra_')).map(v => [v.name, 'x']));
  const plan = deploymentPlan(detail, manifest, 'enabled_fixture', values);
  assert.ok(resultSize(plan) <= RESULT_BUDGET); assert.ok(plan.variables.follow_up);
  assert.equal(plan.variables.total, 60);
  assert.ok(plan.variables.items.every(v => v.domain.suggestions![0] === 'x'.repeat(500)));
  assert.equal(plan.variables.follow_up!.tool, 'get_script_variables');
  const names = plan.variables.items.map(v => v.name);
  let args = plan.variables.follow_up!.args;
  for (;;) {
    const page = await queries.variables({ ...args, include_dynamic: false, limit: 100 } as Parameters<Queries['variables']>[0]);
    assert.ok(resultSize(page) <= RESULT_BUDGET);
    assert.deepEqual([...new Set(page.items.flatMap(v => v.rules ?? []))], page.rules.map(r => r.id));
    names.push(...page.items.map(v => v.name));
    if (!page.next_cursor) break;
    args = { ...args, cursor: page.next_cursor };
  }
  assert.deepEqual(names, Object.keys(values));
});
test('SDK validates every deployment section, evidence path, continuation and mirror error', async () => {
  const { app, sections, framework, manifest } = await fixture();
  const client = new Client({ name: 'deployment-fixture', version: '1' });
  try {
    await client.connect(new StreamableHTTPClientTransport(new URL('https://fixture/mcp'), { fetch: (input, init) => app.fetch(new Request(input, init), { ARTIFACTS_BASE_URL: 'https://fixture' }) }));
    const tools = (await client.listTools()).tools;
    const validators = new Map(tools.map(t => [t.name, new AjvJsonSchemaValidator().getValidator(t.outputSchema!)]));
    const identity = { type: 'lxc', slug: 'fixture' };
    async function call(name: string, args: JsonObject) {
      const result = await client.callTool({ name, arguments: args });
      assert.ok(result.structuredContent); assert.ok(validators.get(name)!(result.structuredContent).valid);
      assert.ok(Buffer.byteLength(JSON.stringify(result)) <= RESULT_BUDGET);
      assert.deepEqual(JSON.parse((result.content[0] as { text: string }).text), result.structuredContent);
      return result.structuredContent as JsonObject;
    }
    for (const include_details of [false, true]) await call('plan_deployment', { ...identity, mirror: 'enabled_fixture', values: { var_brg: 'backbone' }, include_details });
    for (const section of ['effects', 'verification', 'persistence', 'framework']) for (const include_evidence of [false, true]) {
      const rows: unknown[] = []; let cursor: unknown; let pages = 0;
      do {
        const page = await call('get_script', { ...identity, section, include_evidence, ...(cursor ? { cursor } : {}) });
        assert.equal(page.section, section); rows.push(...page.items as unknown[]); pages++;
        if (include_evidence && section !== 'framework') {
          const ids = (page.items as { evidence: string[] }[]).flatMap(row => row.evidence);
          if (section === 'persistence') ids.push('context');
          assert.deepEqual(Object.keys(page.evidence as object).sort(), [...new Set(ids)].sort());
        }
        if (section === 'persistence') assert.ok((page.context as JsonObject).cleanup, 'preservation context on every page');
        if (page.next_cursor && !cursor) {
          for (const changed of [{ section: section === 'effects' ? 'verification' : 'effects' }, { include_evidence: !include_evidence }, { slug: 'other' }]) {
            assert.equal((await call('get_script', { ...identity, section, include_evidence, cursor: page.next_cursor, ...changed })).error && true, true);
          }
        }
        cursor = page.next_cursor;
      } while (cursor);
      if (section === 'framework') assert.equal(rows.length, framework.effects.length + Object.keys(framework.helpers).length);
      else {
        assert.ok(pages > 1); const expected = sections[section].items;
        assert.deepEqual(rows, include_evidence ? expected : expected.map(({ evidence, ...rest }) => rest));
      }
    }
    for (const invalid of [{ section: 'effects', field: '/title' }, { cursor: 'x' }, { include_evidence: true }, { section: 'effects', offset: 0 }]) assert.ok((await call('get_script', { ...identity, ...invalid })).error);
    const missing = await call('plan_deployment', { ...identity, mirror: 'codeberg', values: {}, revision: manifest.revision });
    assert.deepEqual(missing.error, { code: 'invalid_value', message: 'Unknown mirror. Valid mirrors: enabled_fixture.' });
  } finally { await client.close(); }
});
