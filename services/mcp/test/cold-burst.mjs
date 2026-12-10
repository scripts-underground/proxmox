// Real celld ownership regression, not a Node/mock concurrency proof.
// Run inside the project CT with disk-backed TMPDIR. No production test knobs.
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { createHash } from 'node:crypto';
import { spawn } from 'node:child_process';
import { mkdtemp, writeFile, readFile, copyFile } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { once } from 'node:events';
import { Client, StreamableHTTPClientTransport, SUPPORTED_PROTOCOL_VERSIONS } from '@modelcontextprotocol/client';

const bundle = resolve(process.argv[2] ?? 'dist/worker.js');
const expectedFailure = process.argv.includes('--expect-failure');
assert.ok(process.env.TMPDIR && !process.env.TMPDIR.startsWith('/tmp'), 'Set disk-backed TMPDIR');
const work = await mkdtemp(join(process.env.TMPDIR, 'mcp-cold-burst-'));
const revision = '1234567890abcdef';
const indexPath = `/agent/v1/${revision}/index.json`;
const index = JSON.stringify({ schema_version: 1, tag_aliases: {}, scripts: [{ id: 'lxc/jellyfin', type: 'lxc', slug: 'jellyfin', title: 'Jellyfin Media Server', description: 'A media server', tags: ['media-streaming'], cpu: 2, ram: 2048, disk: 8, port: 80, flags: {}, url: 'https://public.example/lxc/jellyfin' }] });
const manifest = JSON.stringify({ schema_version: 1, revision, generated_at: '2026-11-14T00:00:00Z', counts: { scripts: 1, lxc: 1, tags: 1 }, site_url: 'https://public.example', mirrors: { github: { url: 'https://public.example/main' } }, artifacts: [{ path: indexPath.slice(1), sha256: createHash('sha256').update(index).digest('hex') }] });
const counts = { manifest: 0, index: 0 };
let firstResult = false, startedCalls = 0;
const held = new Set();
const timers = new Set();
function later(fn, delay) { const timer = setTimeout(() => { timers.delete(timer); fn(); }, delay); timers.add(timer); }
function json(response, value) { if (!response.destroyed) { response.writeHead(200, { 'Content-Type': 'application/json' }); response.end(value); } }
const fixture = createServer((request, response) => {
  if (request.url === '/agent/v1/manifest.json') {
    counts.manifest++;
    // External fixture delay gives all requests time to enter their cold path.
    later(() => json(response, manifest), 350);
  } else if (request.url === indexPath) {
    counts.index++;
    if (counts.index === 1) json(response, index);
    else if (firstResult) later(() => json(response, index), 200);
    else held.add(response);
  } else { response.writeHead(404); response.end(); }
});
await new Promise(r => fixture.listen(0, '127.0.0.1', r));
const artifactPort = fixture.address().port;
// Reserve a free worker port then let celld bind it.
const reservation = createServer();
await new Promise(r => reservation.listen(0, '127.0.0.1', r));
const port = reservation.address().port;
await new Promise(r => reservation.close(r));
await copyFile(bundle, join(work, 'worker.js'));
await writeFile(join(work, 'wrangler.json'), JSON.stringify({ name: 'mcp-cold-burst-test', main: 'worker.js', no_bundle: true, compatibility_date: '2026-11-14', vars: { ARTIFACTS_BASE_URL: `http://127.0.0.1:${artifactPort}` } }));
let log = '';
function startWorker() {
  const child = spawn('celld', ['dev', work, '--no-watch', '--logs', '--host', '127.0.0.1', '--port', String(port)], {
    detached: true, env: { ...process.env, CELLD_MAX_STATELESS_ISOLATES: '1', CELLD_HANDLER_BUDGET_S: '2' }, stdio: ['ignore', 'pipe', 'pipe']
  });
  child.stdout.on('data', b => { log += b; }); child.stderr.on('data', b => { log += b; });
  return child;
}
let worker = startWorker();
async function stopWorker() {
  if (worker.exitCode !== null || worker.signalCode !== null) return;
  const exited = once(worker, 'exit');
  try { process.kill(-worker.pid, 'SIGTERM'); } catch (error) { if (error.code !== 'ESRCH') throw error; }
  await exited;
}
const client = new Client({ name: 'mcp-cold-burst-test', version: '1' }, { supportedProtocolVersions: ['2026-07-28', ...SUPPORTED_PROTOCOL_VERSIONS], versionNegotiation: { mode: { pin: '2026-07-28' } } });
const wireErrors = [];
let report;
async function ready() {
  const deadline = Date.now() + 30_000;
  for (;;) {
    try { if ((await fetch(`http://127.0.0.1:${port}/`, { signal: AbortSignal.timeout(1000) })).ok) break; } catch {}
    assert.ok(worker.exitCode === null && Date.now() < deadline, `celld readiness failed: ${log}`);
    await new Promise(r => setTimeout(r, 100));
  }
}
try {
  await ready();
  await client.connect(new StreamableHTTPClientTransport(new URL(`http://127.0.0.1:${port}/mcp`), { fetch: async (input, init) => {
    if (typeof init?.body === 'string' && JSON.parse(init.body).method === 'tools/call') startedCalls++;
    const response = await fetch(input, { ...init, signal: AbortSignal.timeout(7000) });
    if (!response.ok) wireErrors.push({ status: response.status, body: await response.clone().text() });
    else if (response.status !== 202) assert.match(response.headers.get('content-type') ?? '', /application\/json/);
    return response;
  } }));
  await client.listTools();
  assert.deepEqual(counts, { manifest: expectedFailure ? 0 : 1, index: 0 }, 'mirror enum reads the manifest only');
  // Retain SDK-advertised schemas, but discard the registration-warmed server
  // isolate. Stateless transport can call the fresh process without a session.
  // This keeps BOTH manifest and index cold for the original ownership proof.
  await stopWorker();
  counts.manifest = 0; counts.index = 0;
  worker = startWorker();
  await ready();
  async function burst() {
    return Promise.allSettled(Array.from({ length: 12 }, async () => {
      const output = await client.callTool({ name: 'search_scripts', arguments: { query: 'jellyfin' } }, undefined, { timeout: 8000 });
      assert.ok(!output.isError, JSON.stringify(output));
      assert.equal(output.structuredContent.revision, revision);
      assert.equal(output.structuredContent.total, 1);
      assert.equal(output.structuredContent.items[0].slug, 'jellyfin');
      if (!firstResult) {
        assert.equal(startedCalls, 12, 'all twelve calls must overlap the cold manifest path');
        firstResult = true;
        for (const response of held) later(() => json(response, index), 200);
        held.clear();
      }
      return 'ok';
    }));
  }
  const cold = await burst(), beforeWarm = { ...counts };
  const warm = await burst();
  assert.deepEqual(counts, beforeWarm, 'warm burst must add zero manifest/index fetches');
  const successes = rows => rows.filter(r => r.status === 'fulfilled').length;
  report = { bundle, bundle_sha256: createHash('sha256').update(await readFile(bundle)).digest('hex'), cold_successes: successes(cold), warm_successes: successes(warm), counts, warm_added_fetches: 0, wireErrors,
    failures: cold.flatMap(r => r.status === 'rejected' ? [String(r.reason)] : []), work };
  console.log(JSON.stringify(report, null, 2));
  if (expectedFailure) {
    assert.ok(report.cold_successes < 12, 'baseline must reproduce failures');
    assert.ok(wireErrors.some(e => e.status === 500 && e.body.includes('handler is waiting on nothing')), 'baseline must reproduce the ownership error, not an unrelated failure');
    assert.equal(report.warm_successes, 12);
    console.log('PASS: original-bundle negative control reproduced cold failures');
  } else {
    assert.equal(report.counts.manifest, 12, 'twelve independently owned cold manifest reads');
    assert.equal(report.cold_successes, 12); assert.equal(report.warm_successes, 12);
    assert.equal(wireErrors.length, 0);
    console.log('PASS: cold 12/12, warm 12/12, warm fetch delta zero');
  }
} finally {
  await client.close();
  for (const timer of timers) clearTimeout(timer);
  for (const response of held) response.destroy();
  fixture.closeAllConnections(); await new Promise(r => fixture.close(r));
  await stopWorker();
  await writeFile(join(work, 'celld.log'), log);
  if (report) await writeFile(join(work, 'results.json'), JSON.stringify(report, null, 2));
}
