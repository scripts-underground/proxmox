// Corpus proof against a built, verified artifact set, inside CT 811 only.
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { createHash } from 'node:crypto';
import { resolve } from 'node:path';
import { prepareSearch, runSearch } from '../src/search.ts';
const root = resolve(process.argv[2] ?? '../../_site');
const manifest = JSON.parse(await readFile(`${root}/agent/v1/manifest.json`, 'utf8'));
const path = `agent/v1/${manifest.revision}/index.json`;
const bytes = await readFile(`${root}/${path}`);
assert.equal(createHash('sha256').update(bytes).digest('hex'), manifest.artifacts.find(a => a.path === path).sha256);
const catalogue = JSON.parse(bytes), index = prepareSearch(catalogue.scripts, catalogue.tag_aliases);
for (const [alias, canonical] of Object.entries(catalogue.tag_aliases)) {
  const target = Array.isArray(canonical) ? canonical : [canonical];
  assert.deepEqual(runSearch(index, '', [alias]).items.map(e => e.id), runSearch(index, '', target).items.map(e => e.id), `alias ${alias}`);
}
const queries = ['ebook', 'ebook library', 'password manager', 'dns adblock', 'media server', 'vpn', 'wiki', 'photos', 'jellyfinn', 'home assistant'];
const rows = queries.map(query => { const r = runSearch(index, query); return { query, total: r.items.length, slugs: r.items.map(e => e.slug), suggestions: r.suggestions }; });
console.log(JSON.stringify({ revision: manifest.revision, index_bytes: bytes.length, rows }, null, 2));
const get = query => rows.find(r => r.query === query).slugs;
const includes = (query, slugs) => slugs.forEach(slug => assert.ok(get(query).includes(slug), `${query}: missing ${slug}`));
assert.deepEqual(get('ebook').slice(0, 7), ['autocaliweb', 'cops', 'komga', 'lazylibrarian', 'readarr', 'shelfmark', 'storyteller']);
includes('ebook', ['bookorbit', 'calibre-web', 'kavita']);
assert.ok(!get('ebook').some(s => ['jupyternotebook', 'livebook'].includes(s)));
includes('ebook library', ['bookorbit', 'cops']);
assert.ok(!get('ebook library').some(s => ['kavita', 'calibre-web', 'komga'].includes(s)));
assert.equal(get('password manager')[0], 'vaultwarden');
includes('password manager', ['alpine-vaultwarden', 'aliasvault', 'passbolt']);
includes('dns adblock', ['adguard', 'alpine-adguard', 'blocky', 'pihole']);
assert.deepEqual(runSearch(index, '', ['dns', 'adblock']).items.map(e => e.slug).sort(),
  catalogue.scripts.filter(e => ['dns', 'adblock'].every(tag => e.tags.includes(tag))).map(e => e.slug).sort());
assert.deepEqual(get('media server').slice(0, 2), ['jellyfin', 'plex']); includes('media server', ['mediamtx', 'emby', 'komga']);
includes('vpn', ['gluetun', 'headscale', 'netbird', 'wireguard', 'alpine-wireguard']);
assert.deepEqual(get('wiki').slice(0, 2), ['leafwiki', 'wikijs']); includes('wiki', ['notediscovery', 'bookstack', 'docmost', 'outline']);
assert.equal(get('photos')[0], 'photoprism'); includes('photos', ['edit-mind', 'ente', 'foldergram', 'immich', 'immichframe', 'lychee']);
assert.deepEqual(rows.find(r => r.query === 'jellyfinn').suggestions.filter(s => s.query === 'jellyfin').map(s => s.query), ['jellyfin']);
assert.equal(get('jellyfinn').length, 0);
assert.deepEqual(get('home assistant').slice(0, 2), ['homeassistant', 'podman-homeassistant']); includes('home assistant', ['matterjs-server', 'matterbridge', 'ps5-mqtt', 'zwave-js-ui']);
console.log('PASS: ten corpus query expectations');
async function compareLiveSearch(client, row) {
  const slugs = [], seen = new Set();
  let cursor;
  do {
    const result = await client.callTool({ name: 'search_scripts', arguments: {
      query: row.query, revision: manifest.revision, ...(cursor ? { cursor } : {}),
    } });
    assert.ok(!result.isError, JSON.stringify(result));
    const page = result.structuredContent;
    assert.equal(page.revision, manifest.revision);
    assert.equal(page.total, row.total);
    if (row.suggestions.length) assert.deepEqual(page.suggestions, row.suggestions);
    slugs.push(...page.items.map(e => e.slug));
    cursor = page.next_cursor;
    if (cursor !== null) {
      assert.ok(typeof cursor === 'string' && cursor.length && !seen.has(cursor), `${row.query}: invalid or repeated cursor`);
      seen.add(cursor);
    }
  } while (cursor !== null);
  assert.deepEqual(slugs, row.slugs, row.query);
}
if (process.argv[3]) {
  const { Client, StreamableHTTPClientTransport, SUPPORTED_PROTOCOL_VERSIONS } = await import('@modelcontextprotocol/client');
  const client = new Client({ name: 'mcp-search-corpus', version: '1' }, { supportedProtocolVersions: ['2026-07-28', ...SUPPORTED_PROTOCOL_VERSIONS], versionNegotiation: { mode: { pin: '2026-07-28' } } });
  try {
    await client.connect(new StreamableHTTPClientTransport(new URL(process.argv[3])));
    for (const row of rows) await compareLiveSearch(client, row);
    console.log('PASS: ten live MCP searches match the shared corpus owner');
  } finally { await client.close(); }
}
