import { test } from 'node:test';
import assert from 'node:assert/strict';
import { Artifacts, Lru, sha256, type Manifest } from '../src/data';
import { GitRefs } from '../src/git-refs';

function manifestFixture(revision = '1234567890abcdef'): Manifest {
  return { schema_version: 1, revision, generated_at: '2026-11-14T00:00:00Z', counts: { scripts: 0, lxc: 0, tags: 0 }, artifacts: [],
    mirrors: { github: { url: 'https://public.example/main' } } };
}

test('bounded LRU refreshes recency, replaces sizes and evicts by bytes', () => {
  const lru = new Lru<string>(2, 4);
  lru.set('a', 'aa', 2); lru.set('b', 'bb', 2); lru.get('a'); lru.set('c', 'cc', 2);
  assert.equal(lru.get('b'), undefined); assert.equal(lru.get('a'), 'aa');
  lru.set('a', 'aaa', 3); assert.equal(lru.get('c'), undefined);
  lru.set('huge', 'xxxxx', 5); assert.equal(lru.get('huge'), undefined);
});
test('manifest TTL, revision pinning, exact-byte digest verification and cache', async () => {
  let time = 0, calls = 0;
  const bytes = new TextEncoder().encode('{"caf\u00e9":1}');
  const hash = await sha256(bytes);
  const manifest = manifestFixture();
  manifest.artifacts.push({ path: `agent/v1/${manifest.revision}/tags.json`, sha256: hash });
  const fetcher: typeof fetch = async input => {
    calls++;
    return new Response(String(input).endsWith('manifest.json') ? JSON.stringify(manifest) : bytes);
  };
  const data = new Artifacts('https://fixture', fetcher, () => time);
  const m = await data.manifest(); await data.manifest(); assert.equal(calls, 1);
  assert.deepEqual(await data.tags(m), { 'caf\u00e9': 1 });
  await data.tags(m); assert.equal(calls, 2);
  time = 300_001; await data.manifest(); assert.equal(calls, 3);
  await assert.rejects(data.revision('0000000000000000'), { code: 'revision_unavailable' });
  const corrupt = new Artifacts('https://fixture', async () => new Response('corrupt'));
  await assert.rejects(corrupt.text(m, m.artifacts[0].path), { code: 'upstream_unavailable' });
  const missing = new Artifacts('https://fixture', async () => new Response('', { status: 404 }));
  await assert.rejects(missing.text(m, m.artifacts[0].path), { code: 'revision_unavailable' });
  await assert.rejects(missing.detail(m, 'absent'), { code: 'script_not_found' });
});
test('a pinned revision refreshes a cached mismatch once, but never accepts the wrong revision', async () => {
  const older = manifestFixture(), newer = manifestFixture('fedcba0987654321');
  let published = older, reads = 0, now = 0;
  const data = new Artifacts('https://fixture', async () => { reads++; return Response.json(published); }, () => now);
  assert.deepEqual(await data.revision(older.revision), older);
  published = newer;
  assert.deepEqual(await data.revision(older.revision), older);
  assert.equal(reads, 1, 'matching pin reuses the cache');
  assert.deepEqual(await data.revision(newer.revision), newer);
  assert.equal(reads, 2, 'cached mismatch refreshes once');
  assert.deepEqual(await data.manifest(), newer);
  assert.equal(reads, 2, 'refresh replaced the cached manifest');
  await assert.rejects(data.revision(older.revision), { code: 'revision_unavailable' });
  assert.equal(reads, 3, 'a fresh mismatch is final');
  now = 300_001;
  await assert.rejects(data.revision(older.revision), { code: 'revision_unavailable' });
  assert.equal(reads, 4, 'an expired entry needs one fresh read, not two');
});
test('GitHub failure is advisory and cached for fifteen minutes', async () => {
  let calls = 0, now = 0;
  const refs = new GitRefs(async () => { calls++; throw new Error('fixture'); }, () => now);
  const variables = [{ name: 'var_lxc_git_repo', default: { kind: 'literal', value: 'owner/repo' }, domain: { kind: 'git_repo' } }, { domain: { kind: 'git_ref' } }] as any;
  assert.deepEqual(await refs.suggestions(variables), { status: 'unavailable' });
  await refs.suggestions(variables); assert.equal(calls, 2);
  now = 900_001; await refs.suggestions(variables); assert.equal(calls, 4);
});
test('overlapping cold loads own separate I/O; completed caches and refreshes remain shared', async () => {
  let time = 0, calls = 0, release!: () => void;
  const gate = new Promise<void>(r => { release = r; });
  const manifest = manifestFixture();
  const data = new Artifacts('https://fixture', async () => { calls++; await gate; return Response.json(manifest); }, () => time);
  const pending = Array.from({ length: 12 }, () => data.manifest());
  assert.equal(calls, 12); release(); await Promise.all(pending);
  await Promise.all(Array.from({ length: 12 }, () => data.manifest())); assert.equal(calls, 12);
  time = 300_001;
  await Promise.all(Array.from({ length: 12 }, () => data.manifest())); assert.equal(calls, 24);
});
test('a slow older manifest load cannot replace a later successful refresh or extend its TTL', async () => {
  const older = manifestFixture(), newer = manifestFixture('fedcba0987654321');
  let time = 0, calls = 0, release!: () => void;
  const slow = new Promise<void>(resolve => { release = resolve; });
  const data = new Artifacts('https://fixture', async () => {
    if (++calls !== 1) return Response.json(newer);
    await slow;
    return Response.json(older);
  }, () => time);
  const late = data.revision(older.revision);
  try {
    assert.equal((await data.revision()).revision, newer.revision);
  } finally { time = 1_000; release(); }
  assert.equal((await late).revision, older.revision);
  assert.equal((await data.revision(newer.revision)).revision, newer.revision);
  assert.equal(calls, 2);
  time = 300_001;
  assert.equal((await data.revision()).revision, newer.revision);
  assert.equal(calls, 3);
});
test('a failed manifest request does not poison a later request', async () => {
  let calls = 0;
  const data = new Artifacts('https://fixture', async () => ++calls === 1 ? new Response('', { status: 503 }) : Response.json(manifestFixture()));
  await assert.rejects(data.manifest(), { code: 'upstream_unavailable' });
  assert.equal((await data.manifest()).revision, '1234567890abcdef');
});

test('ordinary manifest and artifact deadlines survive receipt of headers', async t => {
  for (const target of ['manifest', 'artifact']) await t.test(target, { timeout: 5000 }, async t => {
    t.mock.timers.enable({ apis: ['setTimeout'] });
    const manifest = manifestFixture();
    const path = `agent/v1/${manifest.revision}/tags.json`;
    const text = JSON.stringify(target === 'manifest' ? manifest : { media: 1 });
    const bytes = new TextEncoder().encode(text);
    if (target === 'artifact') manifest.artifacts.push({ path, sha256: await sha256(bytes) });
    let signal: AbortSignal | null | undefined, cancelled = false, hold = true;
    let start!: () => void, finish!: () => void;
    const started = new Promise<void>(resolve => { start = resolve; });
    const held = new Promise<void>(resolve => { finish = resolve; });
    const data = new Artifacts('https://fixture', async (_input, init) => {
      signal = init?.signal;
      if (!hold) return new Response(bytes);
      return new Response(new ReadableStream({
        async pull(controller) {
          start();
          await held;
          if (!cancelled) { controller.enqueue(bytes); controller.close(); }
        },
        cancel() { cancelled = true; },
      }, { highWaterMark: 0 }));
    });
    const read = () => target === 'manifest' ? data.revision() : data.tags(manifest);
    const pending = read();
    const outcome = pending.catch(error => error);
    try {
      await started;
      assert.ok(signal, 'the fetch must already have an abort signal when the body starts');
      t.mock.timers.runAll();
      assert.equal((await outcome).code, 'upstream_unavailable');
      assert.equal(signal.aborted, true);
      assert.equal(cancelled, true);
      hold = false;
      assert.deepEqual(await read(), target === 'manifest' ? manifest : { media: 1 });
    } finally { finish(); await outcome; }
  });
});

test('ordinary manifest and artifact reads stop at the streamed byte cap', async t => {
  for (const target of ['manifest', 'artifact']) await t.test(target, async () => {
    const manifest = manifestFixture();
    const path = `agent/v1/${manifest.revision}/tags.json`;
    const valid = new TextEncoder().encode(JSON.stringify(target === 'manifest' ? manifest : { media: 1 }));
    const chunk = new TextEncoder().encode(' '.repeat(1024 * 1024));
    const combined = new Uint8Array(5 * chunk.byteLength + valid.byteLength);
    combined.fill(32); combined.set(valid, 5 * chunk.byteLength);
    if (target === 'artifact') manifest.artifacts.push({ path, sha256: await sha256(combined) });
    let reads = 0, cancelled = false;
    const data = new Artifacts('https://fixture', async () => new Response(new ReadableStream({
      pull(controller) {
        if (++reads <= 5) controller.enqueue(chunk);
        else { controller.enqueue(valid); controller.close(); }
      },
      cancel() { cancelled = true; },
    }, { highWaterMark: 0 })));
    await assert.rejects(target === 'manifest' ? data.revision() : data.tags(manifest), { code: 'upstream_unavailable' });
    assert.equal(cancelled, true);
    assert.equal(reads, 5);
  });
});

test('manifest accepts a published site base containing a plus in its path', async () => {
  const manifest = { ...manifestFixture(), site_url: 'https://example.test/proxmox+lab' };
  const data = new Artifacts('https://fixture', async () => Response.json(manifest));
  assert.deepEqual(await data.manifest(), manifest);
});

test('invalid manifest records never enter the TTL cache', async t => {
  const valid = manifestFixture();
  const path = `agent/v1/${valid.revision}/index.json`, sha = 'aa'.repeat(32);
  for (const [name, change] of Object.entries({
    nullRecord: { artifacts: [null] }, badDigest: { artifacts: [{ path, sha256: 'invalid' }] },
    badPath: { artifacts: [{ path: 'agent/v1/../manifest.json', sha256: sha }] },
    duplicatePath: { artifacts: [{ path, sha256: sha }, { path, sha256: sha }] },
    badMirror: { mirrors: { github: { url: 'not-an-http-url' } } },
    badSiteProtocol: { site_url: 'ftp://example.test/proxmox' },
    badSiteAuthority: { site_url: 'https:///proxmox' },
    badSiteQuery: { site_url: 'https://example.test/proxmox?' },
    badSiteFragment: { site_url: 'https://example.test/proxmox#' },
  })) await t.test(name, async () => {
    let calls = 0;
    const data = new Artifacts('https://fixture', async () => Response.json(++calls === 1 ? { ...valid, ...change } : valid));
    await assert.rejects(data.manifest(), { code: 'upstream_unavailable' });
    assert.deepEqual(await data.manifest(), valid);
    assert.equal(calls, 2);
  });
});

test('listed 404 or 410 invalidates only the matching cached manifest', async t => {
  for (const status of [404, 410]) await t.test(String(status), async () => {
    const a = manifestFixture(), b = manifestFixture('fedcba0987654321');
    const path = `agent/v1/${a.revision}/index.json`;
    a.artifacts.push({ path, sha256: 'aa'.repeat(32) });
    let manifest = a, manifestReads = 0, fileReads = 0, release!: () => void;
    const gate = new Promise<void>(resolve => { release = resolve; });
    const data = new Artifacts('https://fixture', async input => {
      if (String(input).endsWith('/manifest.json')) { manifestReads++; return Response.json(manifest); }
      if (++fileReads === 1) await gate;
      return new Response(null, { status });
    }, () => 0);
    const snapshot = await data.revision();
    const late = data.text(snapshot, path);
    const lateError = assert.rejects(late, { code: 'revision_unavailable' });
    try {
      manifest = b;
      await assert.rejects(data.text(snapshot, path), { code: 'revision_unavailable' });
      assert.equal((await data.revision()).revision, b.revision);
    } finally { release(); await lateError; }
    assert.equal((await data.revision()).revision, b.revision);
    assert.equal(manifestReads, 2);
  });
});

test('digest-matching invalid index and tag bodies yield typed artifact errors', async () => {
  const manifest = manifestFixture();
  const encoder = new TextEncoder();
  const files = new Map([['index.json', JSON.stringify({ schema_version: 1, scripts: [null], tag_aliases: {} })],
    ['tags.json', JSON.stringify({ media: '2' })]]);
  for (const [name, body] of files) manifest.artifacts.push({ path: `agent/v1/${manifest.revision}/${name}`, sha256: await sha256(encoder.encode(body)) });
  const data = new Artifacts('https://fixture', async input => new Response(files.get(String(input).split('/').pop()!)));
  await assert.rejects(data.searchIndex(manifest), { code: 'upstream_unavailable' });
  await assert.rejects(data.tags(manifest), { code: 'upstream_unavailable' });
});

test('deployment paths are revision-bound and new payloads are validated after hashing', async () => {
  const manifest = manifestFixture();
  const files = new Map<string, unknown>([
    ['framework/lxc.json', { schema_version: 1, effects: null }],
    ['deployment/lxc/fixture/effects.json', { schema_version: 1, section: 'verification', items: [], evidence: {}, authored_status: 'not_authored' }],
  ]);
  const prefix = `agent/v1/${manifest.revision}/`;
  for (const [name, value] of files) manifest.artifacts.push({ path: prefix + name, sha256: await sha256(new TextEncoder().encode(JSON.stringify(value))) });
  const data = new Artifacts('https://fixture', async input => {
    const path = new URL(String(input)).pathname.slice(1);
    return Response.json(path.endsWith('/manifest.json') ? manifest : files.get(path.slice(prefix.length)));
  });
  const snapshot = await data.manifest();
  await assert.rejects(data.framework(snapshot), { code: 'upstream_unavailable' });
  await assert.rejects(data.deploymentSection(snapshot, 'fixture', 'effects'), { code: 'upstream_unavailable' });
  manifest.artifacts[1].path = `${prefix}deployment/lxc/fixture/unknown.json`;
  const invalid = new Artifacts('https://fixture', async () => Response.json(manifest));
  await assert.rejects(invalid.manifest(), { code: 'upstream_unavailable' });
});
