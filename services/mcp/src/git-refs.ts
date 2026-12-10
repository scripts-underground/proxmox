import { Lru, type Descriptor } from './data';
import { withBoundedFetch } from './bounded-fetch';
interface Dynamic { status: 'available' | 'unavailable' | 'not_applicable'; tags?: string[]; branches?: string[] }
const REF_DEADLINE_MS = 1500;
const MAX_REF_BODY_BYTES = 256 * 1024;

function parseRefNames(bytes: Uint8Array): string[] {
  const rows: unknown = JSON.parse(new TextDecoder().decode(bytes));
  if (!Array.isArray(rows)) throw new Error('Invalid GitHub refs response');
  return rows.slice(0, 50).map(row => {
    if (typeof row?.name !== 'string') throw new Error('Invalid GitHub ref name');
    return row.name;
  });
}

export class GitRefs {
  private cache = new Lru<{ expires: number; value: Dynamic }>(64, 1024 * 1024);
  constructor(private fetcher: typeof fetch = fetch, private now = Date.now) {}
  async suggestions(variables: Descriptor[]): Promise<Dynamic> {
    const repo = variables.find(v => v.name === 'var_lxc_git_repo')?.default;
    if (repo?.kind !== 'literal' || !repo.value || !variables.some(v => v.domain.kind === 'git_ref')) return { status: 'not_applicable' };
    const prior = this.cache.get(repo.value);
    if (prior && prior.expires > this.now()) return prior.value;
    const value = await this.load(repo.value);
    this.cache.set(repo.value, { expires: this.now() + 900_000, value }, JSON.stringify(value).length * 2);
    return value;
  }
  private async load(repo: string): Promise<Dynamic> {
    try {
      const [tags, branches] = await withBoundedFetch(this.fetcher, REF_DEADLINE_MS, MAX_REF_BODY_BYTES, read =>
        Promise.all(['tags', 'branches'].map(kind => read(`https://api.github.com/repos/${repo}/${kind}?per_page=50`, {
          Accept: 'application/vnd.github+json', 'User-Agent': 'scripts-underground-mcp',
        }).then(parseRefNames))));
      return { status: 'available', tags, branches };
    } catch { return { status: 'unavailable' }; }
  }
}
