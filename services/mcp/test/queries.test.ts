import { test } from 'node:test';
import assert from 'node:assert/strict';
import { Artifacts, sha256, type Detail } from '../src/data';
import { Queries } from '../src/queries';
import { GitRefs } from '../src/git-refs';
import { resultSize, RESULT_BUDGET } from '../src/results';

async function fixture(site_url?: string, change: (detail: Detail) => void = () => {}) {
  let revision = '1234567890abcdef';
  const entry = { id: 'lxc/fixture', slug: 'fixture', type: 'lxc', title: 'Fixture', description: 'DNS', tags: ['ebook'], cpu: 1, ram: 512, disk: 4, port: 80, flags: {}, url: 'https://public.example/lxc/fixture' };
  const rule = { kind: 'git_precedence', message: 'commit > tag > branch' };
  const source = '#!/bin/bash\ntrue\n';
  const detail = { ...entry, schema_version: 1, notes_markdown: '', links: { repo: null, site: null }, execution_context: 'run as root on the Proxmox host', variables: ['var_first', 'var_second'].map(name => ({ name, label: name, help: null, origin: 'script', sensitive: false,
    default: { kind: 'literal', value: '', operator: ':-' }, domain: { kind: 'string' }, empty_semantics: 'uses_default', rules: [rule], evidence: [{ file: 'fixture.sh', line: 1 }] })),
    source: { path: 'scripts/lxc/fixture.sh', artifact_path: 'source/lxc/fixture.sh', sha256: await sha256(new TextEncoder().encode(source)) } } as Detail;
  change(detail);
  const index = JSON.stringify({ schema_version: 1, scripts: [{ ...entry, title: detail.title, description: detail.description }, { ...entry, slug: 'second', id: 'lxc/second' }], tag_aliases: { ebooks: 'ebook', eBook: 'ebook' } });
  const files = new Map([['index.json', index], ['tags.json', JSON.stringify({ ebook: 2, editing: 1, video: 1 })],
    ['scripts/lxc/fixture.json', JSON.stringify(detail)], ['source/lxc/fixture.sh', source]]);
  const hashes = await Promise.all([...files].map(async ([path, text]) => ({ path, sha256: await sha256(new TextEncoder().encode(text)) })));
  let indexCalls = 0;
  const data = new Artifacts('http://private.example', async input => {
    const path = new URL(String(input)).pathname;
    if (path.endsWith('/manifest.json')) return Response.json({ schema_version: 1, revision, site_url,
      artifacts: hashes.map(a => ({ ...a, path: `agent/v1/${revision}/${a.path}` })), mirrors: { github: { url: 'https://example/main' } },
      generated_at: '2026-11-14T00:00:00Z', counts: { scripts: 2, lxc: 2, tags: 3 } });
    const relative = path.slice(`/agent/v1/${revision}/`.length);
    if (relative === 'index.json') indexCalls++;
    return new Response(files.get(relative), { status: files.has(relative) ? 200 : 404 });
  });
  return { data, queries: new Queries(data, new GitRefs()), indexCalls: () => indexCalls, publish: (next: string) => { revision = next; } };
}
test('search prepares completed values once and binds cursors to normalized semantics and revision', async () => {
  const { data, queries, indexCalls } = await fixture();
  const args = { query: 'fixture DNS', tags: ['eBooks'], limit: 1 };
  const first = await queries.search(args);
  assert.equal(first.total, 2); assert.equal(first.items.length, 1);
  const next = await queries.search({ query: ' FIXTURE-dns ', tags: ['ebook', 'ebook'], limit: 1, cursor: first.next_cursor! });
  assert.equal(next.items.length, 1); assert.equal(next.next_cursor, null);
  assert.notEqual(next.items[0].slug, first.items[0].slug);
  const manifest = await data.manifest();
  assert.equal(await data.searchIndex(manifest), await data.searchIndex(manifest), 'cached prepared object is reused');
  assert.equal(indexCalls(), 1);
  await assert.rejects(queries.search({ ...args, query: 'other', cursor: first.next_cursor! }), { code: 'invalid_value' });
  await assert.rejects(queries.search({ ...args, revision: '0000000000000000' }), { code: 'revision_unavailable' });
  const empty = await queries.search({ query: 'fixxturing', limit: 25 });
  assert.equal(empty.total, 0); assert.ok(empty.guidance); assert.ok(resultSize(empty) <= RESULT_BUDGET);
});
test('search resolves a cursor pin before reading that revision\'s alias index', async () => {
  const older = await fixture(), newer = await fixture();
  const args = { tags: ['eBooks'], limit: 1 };
  const stale = await older.data.manifest();
  newer.publish('fedcba0987654321');
  const first = await newer.queries.search(args);
  older.publish(first.revision);
  assert.notEqual(stale.revision, first.revision);
  assert.ok(first.next_cursor);
  const second = await older.queries.search({ ...args, cursor: first.next_cursor });
  assert.equal(second.revision, first.revision);
  assert.notEqual(second.items[0].slug, first.items[0].slug);
  assert.equal(older.indexCalls(), 1);
});
test('rule references are shared once; evidence remains available without changing meaning', async () => {
  const domain = { kind: 'integer' as const, min: 1, max: 8, bounds_scope: { max: 'framework policy' } };
  const facts = { declared_target: { os: 'debian', version: '13' },
    package_managers: [{ manager: 'apt', command: 'apt', hook: 'install_script', evidence: [{ file: 'fixture.sh', line: 1 }] }],
    requirements: [{ kind: 'libc', message: 'Requires glibc', evidence: [{ file: 'fixture.sh', line: 2 }] }] };
  const { queries } = await fixture(undefined, detail => {
    detail.variables[0].default.value = '2';
    detail.variables[0].domain = domain;
    detail.compatibility = facts;
  });
  const args = { slug: 'fixture', limit: 100, include_dynamic: false };
  const normal = await queries.variables(args), evidence = await queries.variables({ ...args, include_evidence: true });
  assert.equal(normal.rules.length, 1); assert.equal(evidence.rules.length, 1);
  assert.deepEqual(normal.items.map(v => v.rules), [['rule-1'], ['rule-1']]);
  assert.equal(normal.compatibility, undefined);
  assert.deepEqual(evidence.compatibility, facts);
  assert.deepEqual(evidence.items[0].domain, domain);
  for (let i = 0; i < normal.items.length; i++) {
    assert.equal(normal.items[i].origin, undefined);
    assert.deepEqual(normal.items[i].default, evidence.items[i].default);
    const { bounds_scope, ...compact } = evidence.items[i].domain;
    assert.deepEqual(normal.items[i].domain, compact);
    assert.equal(evidence.items[i].origin, 'script'); assert.ok(evidence.items[i].evidence!.length);
  }
  const metadata = await queries.script({ slug: 'fixture' });
  assert.ok('compatibility' in metadata);
  assert.deepEqual(metadata.compatibility, { declared_target: facts.declared_target,
    package_managers: [{ manager: 'apt', command: 'apt', hook: 'install_script' }],
    requirements: [{ kind: 'libc', message: 'Requires glibc' }] });
});
test('tag maps preserve canonical ordering and prefix-bound pagination', async () => {
  const { queries } = await fixture();
  const first = await queries.tags({ prefix: ' E ', limit: 1 });
  assert.deepEqual(first.tags, { ebook: 2 }); assert.equal(first.total, 2);
  assert.ok(first.next_cursor);
  const last = await queries.tags({ prefix: 'e', limit: 1, cursor: first.next_cursor });
  assert.deepEqual(last, { tags: { editing: 1 }, total: 2, next_cursor: null, revision: first.revision });
  await assert.rejects(queries.tags({ prefix: 'v', limit: 1, cursor: first.next_cursor }), { code: 'invalid_value' });
  assert.deepEqual((await queries.tags({ prefix: 'no match', limit: 1 })).tags, {});
});
test('public source provenance is separate from private fetch origin', async () => {
  for (const site of [undefined, 'https://public.example/catalogue/']) {
    const { queries } = await fixture(site);
    const source = await queries.source({ slug: 'fixture', offset: 0, length: 8000 });
    assert.equal(source.source_url, site ? 'https://public.example/catalogue/agent/v1/1234567890abcdef/source/lxc/fixture.sh' : null);
    assert.ok(!String(source.source_url).includes('private.example'));
  }
});
test('scope and names select exact descriptors; rules are the returned page closure', async () => {
  const { queries } = await fixture(undefined, detail => {
    detail.variables[0].rules = [{ kind: 'first', message: 'First rule' }];
    detail.variables[1].rules = [{ kind: 'second', message: 'Second rule' }];
    detail.variables.push({ ...detail.variables[0], name: 'var_framework', origin: 'framework', rules: [{ kind: 'third', message: 'Third rule' }] });
    detail.flags = { enabled: true, disabled: false };
  });
  const args = { slug: 'fixture', limit: 100, include_dynamic: false };
  const normal = await queries.variables(args);
  assert.deepEqual(normal.items.map(v => v.name), ['var_first', 'var_second']);
  assert.deepEqual(normal.framework_names, ['var_framework']); assert.equal(normal.framework_total, 1);
  const metadata = await queries.script({ slug: 'fixture' });
  assert.ok('script_variable_names' in metadata);
  assert.deepEqual(metadata.script_variable_names, ['var_first', 'var_second']);
  assert.deepEqual(metadata.framework_variable_names, ['var_framework']);
  assert.deepEqual(metadata.flags, { enabled: true });
  assert.equal(Object.hasOwn(metadata, 'variable_names'), false);
  assert.equal(Object.hasOwn(metadata, 'framework_variable_total'), false);
  assert.deepEqual(normal.rules.map(r => r.kind), ['first', 'second']);
  const all = await queries.variables({ ...args, scope: 'all' });
  assert.deepEqual(all.items.map(v => v.name), ['var_first', 'var_second', 'var_framework']); assert.equal(all.framework_names, undefined);
  const framework = await queries.variables({ ...args, scope: 'framework' });
  assert.deepEqual(framework.items.map(v => v.name), ['var_framework']); assert.equal(framework.rules[0].kind, 'third');
  const named = await queries.variables({ ...args, names: [metadata.framework_variable_names[0], metadata.script_variable_names[0]] });
  assert.deepEqual(named.items.map(v => v.name), ['var_framework', 'var_first']);
  assert.deepEqual(named.rules.map(r => r.kind), ['third', 'first']);
  assert.equal((await queries.variables({ ...args, names: [] })).items.length, 0);
  await assert.rejects(queries.variables({ ...args, names: ['var_first', 'NEVER_ECHO_THIS'] }), error => {
    assert.equal((error as Error).message.includes('NEVER_ECHO_THIS'), false); return (error as { code: string }).code === 'unknown_variable';
  });
  const first = await queries.variables({ ...args, limit: 1 });
  assert.deepEqual(first.rules.map(r => r.kind), ['first']); assert.deepEqual(first.items[0].rules, ['rule-1']);
  for (const selectors of [{ scope: 'all' as const }, { names: ['var_first'] }, { include_evidence: true }, { include_dynamic: true }]) {
    await assert.rejects(queries.variables({ ...args, cursor: first.next_cursor!, ...selectors }), { code: 'invalid_value' });
  }
});
test('framework name discovery is bounded, complete and cursor-paged', async () => {
  const { queries } = await fixture(undefined, detail => {
    detail.variables.push(...Array.from({ length: 120 }, (_, i) => ({ ...detail.variables[0], name: `var_framework_${i}_${'x'.repeat(300)}`, origin: 'framework' as const })));
  });
  const names: string[] = [], items: string[] = []; let cursor: string | null = null, pages = 0;
  do {
    const page = await queries.variables({ slug: 'fixture', limit: 100, include_dynamic: false, ...(cursor ? { cursor } : {}) });
    assert.ok(resultSize(page) <= RESULT_BUDGET); pages++;
    names.push(...(page.framework_names ?? [])); items.push(...page.items.map(v => v.name)); cursor = page.next_cursor;
  } while (cursor);
  assert.equal(names.length, 120); assert.equal(new Set(names).size, 120); assert.ok(pages > 1);
  assert.deepEqual(items, ['var_first', 'var_second']);
});
test('snippets are marked and recoverable without changing full-description search', async () => {
  const description = 'DNS ' + 'long '.repeat(100) + 'needle';
  const { queries } = await fixture(undefined, detail => { detail.description = description; detail.flags = { disabled: false }; });
  const found = await queries.search({ query: 'needle', limit: 10 });
  assert.equal(found.total, 1); const item = found.items[0];
  assert.ok(Array.from(item.snippet).length <= 160); assert.match(item.snippet, / \[truncated\]$/);
  assert.deepEqual(Object.keys(item).sort(), ['matched', 'slug', 'snippet', 'tags', 'title']);
  const full = await queries.script({ slug: item.slug, revision: found.revision });
  assert.ok('description' in full);
  assert.equal(full.description, description);
  assert.equal('flags' in full, false);
});
test('single oversized prose entries recover losslessly; constraints and defaults never truncate', async () => {
  const long = '\u00e9\ud83d\ude80"\\\n'.repeat(5000), fallback = 'critical-default';
  const { queries } = await fixture(undefined, detail => {
    detail.notes_markdown = long; detail.variables[0].help = long;
    detail.variables[0].default.value = fallback; detail.variables[0].domain.pattern = '^critical-default$';
    detail.title = long;
  });
  const metadata = await queries.script({ slug: 'fixture' });
  assert.ok('script_variable_names' in metadata);
  assert.ok(resultSize(metadata) <= RESULT_BUDGET);
  assert.ok(metadata.truncated?.some(t => t.field === 'notes_markdown'));
  const variable = await queries.variables({ slug: 'fixture', names: ['var_first'], include_dynamic: false, limit: 100 });
  assert.ok(resultSize(variable) <= RESULT_BUDGET); assert.match(variable.items[0].help!, / \[truncated\]$/);
  assert.equal(variable.items[0].default.value, fallback); assert.equal(variable.items[0].domain.pattern, '^critical-default$');
  for (const output of [metadata, variable]) {
    for (const mark of output.truncated ?? []) {
      let text = '', offset: number | null = 0;
      do {
        const chunk = await queries.script({ ...(mark.follow_up.args as { slug: string; field: string }), offset, length: 8000 });
        assert.ok('text' in chunk);
        assert.ok(resultSize(chunk) <= RESULT_BUDGET); text += chunk.text; offset = chunk.next_offset!;
      } while (offset !== null);
      assert.equal(text, long);
    }
  }
  const search = await queries.search({ query: 'DNS', limit: 10 });
  assert.ok(resultSize(search) <= RESULT_BUDGET); assert.ok(search.truncated?.some(t => t.field === 'items/0/title'));
  assert.equal(search.items[0].slug, 'fixture');
  await assert.rejects(queries.script({ slug: 'fixture', field: '/variables/0/default/value' }), { code: 'invalid_value' });
  await assert.rejects(queries.script({ slug: 'fixture', field: '/variables/999/help' }), { code: 'invalid_value' });
  await assert.rejects(queries.script({ slug: 'fixture', offset: 1 }), { code: 'invalid_value' });
});
