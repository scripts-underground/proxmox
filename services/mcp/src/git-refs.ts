import { Lru, type Descriptor } from './data';
interface Dynamic { status: 'available' | 'unavailable' | 'not_applicable'; tags?: string[]; branches?: string[] }
export class GitRefs {
  private cache = new Lru<{ expires: number; value: Dynamic }>(64, 1024 * 1024);
  constructor(private fetcher: typeof fetch = fetch, private now = Date.now) {}
  async suggestions(variables: Descriptor[]): Promise<Dynamic> {
    const repo = variables.find(v => v.name === 'var_lxc_git_repo')?.default;
    if (repo?.kind !== 'literal' || !repo.value || !variables.some(v => v.domain.kind === 'git_ref')) return { status: 'not_applicable' };
    const prior = this.cache.get(repo.value);
    if (prior && prior.expires > this.now()) return prior.value;
    let value: Dynamic;
    try {
      const lists = await Promise.all(['tags', 'branches'].map(async kind => {
        const response = await this.fetcher(`https://api.github.com/repos/${repo.value}/${kind}?per_page=50`, { headers: { Accept: 'application/vnd.github+json', 'User-Agent': 'scripts-underground-mcp' } });
        if (!response.ok) throw new Error();
        const rows = await response.json() as { name: string }[];
        return rows.slice(0, 50).map(v => v.name);
      }));
      value = { status: 'available', tags: lists[0], branches: lists[1] };
    } catch { value = { status: 'unavailable' }; }
    this.cache.set(repo.value, { expires: this.now() + 900_000, value }, JSON.stringify(value).length * 2);
    return value;
  }
}
