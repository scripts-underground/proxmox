import { test } from 'node:test';
import assert from 'node:assert/strict';
import { canonicalTags, prepareSearch, queryWords, runSearch, words } from '../src/search';
const entry = (slug: string, title: string, tags: string[] = [], description = '') => ({ id: `lxc/${slug}`, slug, title, tags, description });
const entries = [entry('notebook', 'JupyterNotebook', [], 'Notebook server'), entry('livebook', 'Livebook'),
  entry('cops', 'COPS', ['ebook'], 'A Calibre library'), entry('bookorbit', 'BookOrbit', [], 'An eBook library'),
  entry('vaultwarden', 'Vaultwarden', ['password-manager']), entry('pihole', 'Pi-hole', ['dns', 'adblock']),
  entry('photoprism', 'PhotoPrism', ['photo']), entry('jellyfin', 'Jellyfin Media Server', ['media-streaming']),
  entry('wiki', 'Wiki.js'), entry('leaf', 'LeafWiki')];
const index = prepareSearch(entries, { eBook: 'ebook', ebooks: 'ebook', photos: 'photo', 'finance;expense-sharing': ['finance', 'expense-sharing'] });
const slugs = (query: string, tags?: string[]) => runSearch(index, query, tags).items.map(e => e.slug);
test('one lexical normalizer handles CamelCase, acronyms, mixed ebook spelling and separators', () => {
  assert.deepEqual(words('# PhotoPrism/JupyterNotebook eBooks NoSQL MediaMTX'), ['photo', 'prism', 'jupyter', 'notebook', 'ebook', 'nosql', 'media', 'mtx']);
  assert.deepEqual(words('eBOOK EBOOK photos libraries dns rss nosql'), ['ebook', 'ebook', 'photo', 'library', 'dns', 'rss', 'nosql']);
  assert.deepEqual(queryWords('password-manager password'), ['password', 'manager']);
});
test('search treats built-in property names as literal query, catalogue and tag text', () => {
  const names = ['constructor', '__proto__', 'toString'];
  const literal = prepareSearch(names.map((name, i) => entry(`literal${i}`, name, [name.toLowerCase()])));
  for (const [i, name] of names.entries()) {
    const word = name.replaceAll('_', '').toLowerCase();
    assert.deepEqual(queryWords(name), [word]);
    assert.deepEqual(runSearch(literal, name, [name]).items.map(e => e.slug), [`literal${i}`]);
  }
});
test('exact and prefix words, never interior substrings; short tokens require exact', () => {
  assert.deepEqual(slugs('ebook'), ['cops', 'bookorbit']);
  assert.deepEqual(slugs('password manager'), ['vaultwarden']);
  assert.deepEqual(slugs('password-manager'), slugs('password manager'));
  assert.deepEqual(slugs('dns adblock'), ['pihole']);
  assert.deepEqual(slugs('adblock dns'), ['pihole']);
  assert.deepEqual(slugs('photos'), ['photoprism']);
  assert.deepEqual(slugs('jell'), ['jellyfin']);
  assert.deepEqual(slugs('je'), []);
  assert.deepEqual(slugs('ebook nonexistent'), []);
});
test('query casing never adds required terms and indexed CamelCase still matches', () => {
  for (const query of ['Jellyfin', 'JELLYFIN', 'JellyFin']) {
    assert.deepEqual(queryWords(query), ['jellyfin']);
    assert.deepEqual(slugs(query), ['jellyfin']);
  }
  for (const query of ['JupyterNotebook', 'jupyternotebook', 'JUPYTERNOTEBOOK', 'jupyter notebook']) {
    assert.deepEqual(slugs(query), ['notebook']);
  }
});
test('query normalization keeps only the first 16 distinct normalized words', () => {
  const tokens = Array.from({ length: 40 }, (_, i) => `w${i}`);
  const normalized = queryWords(`W0 ${tokens.join(' ')}`);
  assert.equal(normalized.length, 16);
  assert.deepEqual(normalized, tokens.slice(0, 16));
});
test('weights take per-token best field, phrase bonuses respect individual tag boundaries', () => {
  const fixture = prepareSearch([entry('a', 'Neutral A', ['password', 'manager']), entry('b', 'Neutral B', ['password-manager']), entry('c', 'Password Manager', [], 'password manager password manager')]);
  assert.deepEqual(runSearch(fixture, 'password manager').items.map(e => e.slug), ['c', 'b', 'a']);
  assert.deepEqual(runSearch(fixture, 'password password manager').items.map(e => e.slug), ['c', 'b', 'a']);
  const tied = prepareSearch([entry('z', 'Alpha', ['dns']), entry('a', 'Alpha', ['dns']), entry('b', 'Beta', ['dns'])]);
  assert.deepEqual(runSearch(tied, 'dns').items.map(e => e.slug), ['a', 'z', 'b']);
});
test('canonical aliases, filter AND, unknown guidance and normalized cursor inputs', () => {
  assert.deepEqual(canonicalTags([' PHOTOS ', 'photo', 'finance;expense-sharing'], index.aliases), ['expense-sharing', 'finance', 'photo']);
  assert.deepEqual(slugs('', [' eBooks ']), ['cops']);
  assert.deepEqual(slugs('', ['dns', 'adblock']), ['pihole']);
  assert.deepEqual(slugs('dns', ['ebook']), []);
  assert.match(runSearch(index, '', ['unknown']).guidance!, /Unknown tags/);
});
test('typo suggestions preserve filters and other words; only useful distance-one corrections', () => {
  const result = runSearch(index, 'jellyfinn');
  assert.equal(result.items.length, 0); assert.deepEqual(result.suggestions, [{ query: 'jellyfin', total: 1 }]);
  assert.deepEqual(runSearch(index, 'jellyfinn media', ['media-streaming']).suggestions, [{ query: 'jellyfin media', total: 1 }]);
  assert.deepEqual(runSearch(index, 'jellyfinn', ['ebook']).suggestions, []);
  assert.deepEqual(runSearch(index, 'wikii').suggestions, [{ query: 'wiki', total: 2 }]);
  assert.deepEqual(runSearch(index, 'wkii').suggestions, []);
  assert.deepEqual(runSearch(index, 'jellyfin').suggestions, []);
});
test('typo suggestions bound ranked candidates even on long queries and empty filtered results', () => {
  const limit = 32;
  const tokens = Array.from({ length: 128 }, (_, i) => `word${i}`);
  const words = tokens.join(' ');
  const variants = [...'bcdefghijklmnopqrstuvwxyz'].flatMap(c => [`${c}aaaa`, `a${c}aaa`]).sort();
  const index = prepareSearch(variants.map(name => entry(name, name, ['sample'], words)));
  const { entries } = index;
  let rankings = 0;
  const fixture = { ...index, get entries() { rankings++; return entries; } };
  const result = runSearch(fixture, `aaaaa ${words}`, ['sample']);
  assert.deepEqual(result.items, []);
  assert.deepEqual(result.suggestions.map(s => s.query.split(' ')[0]), variants.slice(0, limit));
  assert.ok(result.suggestions.every(s => s.total === 1 && s.query.endsWith(` ${tokens.slice(0, 15).join(' ')}`)));
  assert.equal(rankings, 1 + limit);
  rankings = 0;
  assert.deepEqual(runSearch(fixture, `aaaaa ${words}`, ['other']).suggestions, []);
  assert.equal(rankings, 1 + limit);
});
