import { test } from 'node:test';
import assert from 'node:assert/strict';
import { Artifacts, Lru, sha256, type Manifest } from '../src/data';
import { GitRefs } from '../src/git-refs';

test('bounded LRU refreshes recency, replaces sizes and evicts by bytes', () => {
  const lru = new Lru<string>(2, 4);
  lru.set('a', 'aa', 2); lru.set('b', 'bb', 2); lru.get('a'); lru.set('c', 'cc', 2);
  assert.equal(lru.get('b'), undefined); assert.equal(lru.get('a'), 'aa');
  lru.set('a', 'aaa', 3); assert.equal(lru.get('c'), undefined);
  lru.set('huge', 'xxxxx', 5); assert.equal(lru.get('huge'), undefined);
});
test('manifest TTL, revision pinning, exact-byte digest verification and cache', async () => {
  let time = 0, calls = 0;
  const bytes = new TextEncoder().encode('{"value":"cafe \u00e9"}');
  const hash = await sha256(bytes);
  const manifest = { schema_version: 1, revision: '1234567890abcdef', artifacts: [{ path: 'agent/v1/1234567890abcdef/test.json', sha256: hash }] } as Manifest;
  const fetcher: typeof fetch = async input => {
    calls++;
    return new Response(String(input).endsWith('manifest.json') ? JSON.stringify(manifest) : bytes);
  };
  const data = new Artifacts('https://fixture', fetcher, () => time);
  const m = await data.manifest(); await data.manifest(); assert.equal(calls, 1);
  assert.deepEqual(await data.json(m, 'test.json'), { value: 'cafe \u00e9' });
  await data.json(m, 'test.json'); assert.equal(calls, 2);
  time = 300_001; await data.manifest(); assert.equal(calls, 3);
  await assert.rejects(data.revision('0000000000000000'), { code: 'revision_unavailable' });
  const corrupt = new Artifacts('https://fixture', async () => new Response('corrupt'));
  await assert.rejects(corrupt.text(m, m.artifacts[0].path), { code: 'upstream_unavailable' });
  const missing = new Artifacts('https://fixture', async () => new Response('', { status: 404 }));
  await assert.rejects(missing.text(m, m.artifacts[0].path), { code: 'revision_unavailable' });
  await assert.rejects(missing.detail(m, 'absent'), { code: 'script_not_found' });
});
test('GitHub failure is advisory and cached for fifteen minutes', async () => {
  let calls = 0, now = 0;
  const refs = new GitRefs(async () => { calls++; throw new Error('fixture'); }, () => now);
  const variables = [{ name: 'var_lxc_git_repo', default: { kind: 'literal', value: 'owner/repo' }, domain: { kind: 'git_repo' } }, { domain: { kind: 'git_ref' } }] as any;
  assert.deepEqual(await refs.suggestions(variables), { status: 'unavailable' });
  await refs.suggestions(variables); assert.equal(calls, 2);
  now = 900_001; await refs.suggestions(variables); assert.equal(calls, 4);
});
