// Pure browser-compatible search contract. No transport, storage or dependencies.
export const SEARCH_VERSION = 2;
export type MatchField = 'title' | 'slug' | 'tags' | 'description';
export type TagAliases = Record<string, string | string[]>;
export interface SearchEntry { id: string; slug: string; title: string; description: string; tags: string[] }
const lexical = new Map([['ebooks', 'ebook'], ['photos', 'photo'], ['libraries', 'library']]);
const CORRECTION_LIMIT = 32;
const QUERY_WORD_LIMIT = 16;
export const compare = (a: string, b: string) => a < b ? -1 : a > b ? 1 : 0;
function normalizeWords(value: string): string[] {
  return value.toLowerCase().split(/[^a-z0-9]+/).filter(Boolean).map(w => lexical.get(w) ?? w);
}
export function words(value: string): string[] {
  return normalizeWords(value.replace(/\b(?:eBooks?|nosql)\b/gi, v => v.toLowerCase())
    .replace(/([A-Z]+)([A-Z][a-z])/g, '$1 $2').replace(/([a-z0-9])([A-Z])/g, '$1 $2'));
}
export function queryWords(query = '', warnings?: string[]) {
  const tokens = [...new Set(normalizeWords(query))];
  if (tokens.length > QUERY_WORD_LIMIT) {
    warnings?.push(`Only the first ${QUERY_WORD_LIMIT} distinct words were searched; extra words were dropped.`);
    tokens.length = QUERY_WORD_LIMIT;
  }
  return tokens;
}
export function canonicalTags(tags: string[], aliases: TagAliases = {}): string[] {
  const normalized = new Map(Object.entries(aliases).map(([key, value]) => [key.trim().toLowerCase(), value]));
  return [...new Set(tags.flatMap(tag => {
    const key = tag.trim().toLowerCase();
    const value = normalized.get(key) ?? key;
    return Array.isArray(value) ? value : [value];
  }))].sort(compare);
}
function indexField(name: MatchField, value: string, weight: number) {
  const tokens = words(value);
  // Keep whole spellings as exact-match alternatives, not phrase positions.
  const wholeWords = normalizeWords(value).filter(word => !tokens.includes(word));
  return { name, tokens, wholeWords, weight };
}
interface Prepared<T> { entry: T; fields: ReturnType<typeof indexField>[]; title: string }
export interface SearchIndex<T extends SearchEntry> { entries: Prepared<T>[]; vocabulary: string[]; aliases: TagAliases; tags: Set<string> }
export function prepareSearch<T extends SearchEntry>(entries: T[], aliases: TagAliases = {}): SearchIndex<T> {
  const vocabulary = new Set<string>();
  return { aliases, tags: new Set(entries.flatMap(e => e.tags)), entries: entries.map(entry => {
    const title = indexField('title', entry.title, 100), slug = indexField('slug', entry.slug, 70);
    const tags = entry.tags.map(tag => indexField('tags', tag, 40));
    for (const { tokens, wholeWords } of [title, slug, ...tags]) [...tokens, ...wholeWords].forEach(w => vocabulary.add(w));
    return { entry, title: title.tokens.join(' '), fields: [title, slug, ...tags, indexField('description', entry.description, 10)] };
  }), vocabulary: [...vocabulary].sort(compare) };
}
function phrase(tokens: string[], query: string[]): boolean {
  return tokens.some((_, i) => query.every((word, j) => tokens[i + j] === word));
}
function ranked<T extends SearchEntry>(index: SearchIndex<T>, query: string[], tags: string[]) {
  return index.entries.flatMap(prepared => {
    if (!tags.every(t => prepared.entry.tags.includes(t))) return [];
    let score = 0;
    const matched = new Set<MatchField>();
    for (const token of query) {
      let best = 0;
      for (const field of prepared.fields) {
        const factor = field.tokens.includes(token) || field.wholeWords.includes(token) ? 1 : token.length >= 3 && field.tokens.some(w => w.startsWith(token)) ? 0.6 : 0;
        if (factor) matched.add(field.name);
        best = Math.max(best, field.weight * factor);
      }
      if (!best) return [];
      score += best;
    }
    if (query.length >= 2) score += Math.max(0, ...prepared.fields.filter(f => phrase(f.tokens, query)).map(f => f.weight));
    return [{ ...prepared, score, matched: (['title', 'slug', 'tags', 'description'] as const).filter(name => matched.has(name)) }];
  }).sort((a, b) => b.score - a.score || compare(a.title, b.title) || compare(a.entry.slug, b.entry.slug) || compare(a.entry.id, b.entry.id))
    .map(p => ({ entry: p.entry, matched: p.matched }));
}
// Exactly one insertion, deletion or substitution. No fuzzy result substitution.
function distanceOne(a: string, b: string): boolean {
  if (a === b || Math.abs(a.length - b.length) > 1) return false;
  let i = 0, j = 0, edits = 0;
  while (i < a.length && j < b.length) {
    if (a[i] === b[j]) { i++; j++; continue; }
    if (++edits > 1) return false;
    if (a.length >= b.length) i++;
    if (b.length >= a.length) j++;
  }
  return edits + (a.length - i) + (b.length - j) === 1;
}
function suggestCorrections<T extends SearchEntry>(index: SearchIndex<T>, tokens: string[], tags: string[]) {
  const matches: { position: number; replacement: string; total: number }[] = [];
  const corrected = tokens.slice();
  let remaining = CORRECTION_LIMIT;
  // A correction differs at exactly one position, and the vocabulary is unique.
  // Visit in query order, then vocabulary order, without keeping a set of queries.
  positions: for (const [position, token] of tokens.entries()) {
    if (token.length < 5) continue;
    for (const replacement of index.vocabulary) {
      if (!distanceOne(token, replacement)) continue;
      corrected[position] = replacement;
      const total = ranked(index, corrected, tags).length;
      corrected[position] = token;
      if (total) matches.push({ position, replacement, total });
      if (--remaining === 0) break positions;
    }
  }
  return matches.map(({ position, replacement, total }) => {
    corrected[position] = replacement;
    const query = corrected.join(' ');
    corrected[position] = tokens[position];
    return { query, total };
  }).sort((a, b) => b.total - a.total || compare(a.query, b.query));
}
export function runSearch<T extends SearchEntry>(index: SearchIndex<T>, query = '', requestedTags: string[] = []) {
  const warnings: string[] = [];
  const tokens = queryWords(query, warnings), tags = canonicalTags(requestedTags, index.aliases);
  const hits = ranked(index, tokens, tags), items = hits.map(hit => hit.entry);
  const suggestions = items.length ? [] : suggestCorrections(index, tokens, tags);
  const unknown = tags.filter(t => !index.tags.has(t));
  return { items, hits, tokens, tags, suggestions, warnings,
    ...(!items.length ? { guidance: unknown.length ? `Unknown tags: ${unknown.join(', ')}. Use list_tags for canonical IDs; all tags must match.`
      : suggestions.length ? 'Did you mean one of the suggested queries? No correction was applied.'
      : 'All query words and all tags must match. Try fewer keywords or use list_tags.' } : {}) };
}
