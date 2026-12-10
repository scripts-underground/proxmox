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
