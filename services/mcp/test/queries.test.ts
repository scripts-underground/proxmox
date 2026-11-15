import { test } from 'node:test';
import assert from 'node:assert/strict';
import { Artifacts, sha256, type Detail } from '../src/data';
import { Queries } from '../src/queries';
import { GitRefs } from '../src/git-refs';
import { resultSize, RESULT_BUDGET } from '../src/results';

async function fixture(site_url?: string) {
  const revision = '1234567890abcdef';
  const entry = { id: 'lxc/fixture', slug: 'fixture', type: 'lxc', title: 'Fixture', description: 'DNS', tags: ['ebook'], cpu: 1, ram: 512, disk: 4, port: 80, flags: {}, url: 'https://public.example/lxc/fixture' };
  const rule = { kind: 'git_precedence', message: 'commit > tag > branch' };
  const source = '#!/bin/bash\ntrue\n';
  const detail = { ...entry, variables: ['first', 'second'].map(name => ({ name, label: name, help: null, origin: 'script', sensitive: false,
    default: { kind: 'literal', value: '', operator: ':-' }, domain: { kind: 'string' }, empty_semantics: 'uses_default', rules: [rule], evidence: [{ file: 'fixture.sh', line: 1 }] })),
    source: { artifact_path: 'source/lxc/fixture.sh', sha256: await sha256(new TextEncoder().encode(source)) } } as Detail;
  const index = JSON.stringify({ scripts: [entry, { ...entry, slug: 'second', id: 'lxc/second' }], tag_aliases: { ebooks: 'ebook', eBook: 'ebook' } });
  const files = new Map([['index.json', index], ['scripts/lxc/fixture.json', JSON.stringify(detail)], ['source/lxc/fixture.sh', source]]);
  const artifacts = await Promise.all([...files].map(async ([path, text]) => ({ path: `agent/v1/${revision}/${path}`, sha256: await sha256(new TextEncoder().encode(text)) })));
  let indexCalls = 0;
  const data = new Artifacts('http://private.example', async input => {
    const path = new URL(String(input)).pathname;
    if (path.endsWith('/manifest.json')) return Response.json({ schema_version: 1, revision, site_url, artifacts });
    const relative = path.slice(`/agent/v1/${revision}/`.length);
    if (relative === 'index.json') indexCalls++;
    return new Response(files.get(relative), { status: files.has(relative) ? 200 : 404 });
  });
  return { data, queries: new Queries(data, new GitRefs()), indexCalls: () => indexCalls };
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
test('rule references are shared once; evidence remains available without changing meaning', async () => {
  const { queries } = await fixture();
  const args = { slug: 'fixture', limit: 100, include_dynamic: false };
  const normal = await queries.variables(args), evidence = await queries.variables({ ...args, include_evidence: true });
  assert.equal(normal.rules.length, 1); assert.equal(evidence.rules.length, 1);
  assert.deepEqual(normal.items.map(v => v.rules), [['rule-1'], ['rule-1']]);
  for (let i = 0; i < normal.items.length; i++) {
    assert.equal(normal.items[i].origin, undefined);
    assert.deepEqual(normal.items[i].default, evidence.items[i].default);
    assert.deepEqual(normal.items[i].domain, evidence.items[i].domain);
    assert.equal(evidence.items[i].origin, 'script'); assert.ok(evidence.items[i].evidence!.length);
  }
});
test('public source provenance is separate from private fetch origin', async () => {
  for (const site of [undefined, 'https://public.example/catalogue/']) {
    const { queries } = await fixture(site);
    const source = await queries.source({ slug: 'fixture', offset: 0, length: 8000 });
    assert.equal(source.source_url, site ? 'https://public.example/catalogue/agent/v1/1234567890abcdef/source/lxc/fixture.sh' : null);
    assert.ok(!String(source.source_url).includes('private.example'));
  }
});
