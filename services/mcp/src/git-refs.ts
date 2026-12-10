import { Lru, type Descriptor } from './data';
interface Dynamic { status: 'available' | 'unavailable' | 'not_applicable'; tags?: string[]; branches?: string[] }
const REF_DEADLINE_MS = 1500;
const MAX_REF_BODY_BYTES = 256 * 1024;

async function readRefNames(response: Response, signal: AbortSignal): Promise<string[]> {
  if (!response.ok || signal.aborted || !response.body) {
    void response.body?.cancel().catch(() => {});
    throw new Error('GitHub refs unavailable');
  }
  const reader = response.body.getReader();
  const cancel = () => { void reader.cancel().catch(() => {}); };
  signal.addEventListener('abort', cancel, { once: true });
  const decoder = new TextDecoder();
  let text = '', bytes = 0;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (signal.aborted) throw new Error('GitHub refs aborted');
      if (done) break;
      bytes += value.byteLength;
      if (bytes > MAX_REF_BODY_BYTES) throw new Error('GitHub refs response too large');
      text += decoder.decode(value, { stream: true });
    }
    const rows: unknown = JSON.parse(text + decoder.decode());
    if (!Array.isArray(rows)) throw new Error('Invalid GitHub refs response');
    return rows.slice(0, 50).map(row => {
      if (typeof row?.name !== 'string') throw new Error('Invalid GitHub ref name');
      return row.name;
    });
  } catch (error) { cancel(); throw error; }
  finally { signal.removeEventListener('abort', cancel); reader.releaseLock(); }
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
    const controller = new AbortController();
    let timer: ReturnType<typeof setTimeout> | undefined;
    // A single deadline covers both parallel fetches and their complete bodies.
    // Race as well as aborting so a stalled transport cannot hold the page open.
    const deadline = new Promise<never>((_, reject) => {
      timer = setTimeout(() => reject(new Error('GitHub refs deadline exceeded')), REF_DEADLINE_MS);
    });
    try {
      const lists = Promise.all(['tags', 'branches'].map(kind => this.fetchNames(repo, kind, controller.signal)));
      const [tags, branches] = await Promise.race([lists, deadline]);
      return { status: 'available', tags, branches };
    } catch {
      controller.abort();
      return { status: 'unavailable' };
    } finally { if (timer !== undefined) clearTimeout(timer); }
  }
  private async fetchNames(repo: string, kind: string, signal: AbortSignal): Promise<string[]> {
    const response = await this.fetcher(`https://api.github.com/repos/${repo}/${kind}?per_page=50`, {
      signal, headers: { Accept: 'application/vnd.github+json', 'User-Agent': 'scripts-underground-mcp' },
    });
    return readRefNames(response, signal);
  }
}
