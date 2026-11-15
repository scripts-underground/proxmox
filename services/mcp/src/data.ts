// Wire types: tools/agent/README.md and agent/v1/schema/*.json.
import { prepareSearch, type SearchIndex, type TagAliases } from './search';
export interface Domain {
  kind: 'enum' | 'integer' | 'string' | 'git_ref' | 'git_repo' | 'commit';
  values?: string[]; min?: number | string; max?: number | string; pattern?: string;
  suggestions?: string[]; allow_empty?: boolean; max_length?: number;
  format?: 'ipv4' | 'ipv4_network' | 'absolute_path';
  unit?: string; bounds_scope?: { min?: string; max?: string }; example?: string;
}
export interface Evidence { file: string; line: number }
export interface Compatibility {
  declared_target: { os: string; version: string };
  package_managers: { manager: string; command: string; hook: string; evidence: Evidence[] }[];
  requirements: { kind: string; message: string; os?: string; version?: string; excluded_os?: string[]; architecture?: string; evidence: Evidence[] }[];
}
export interface Descriptor {
  name: string; origin: 'script' | 'framework'; label: string; help: string | null;
  sensitive: boolean;
  default: { kind: 'literal' | 'expression' | 'host_derived' | 'none'; value?: string; operator?: ':-' | '-' };
  empty_semantics: 'uses_default' | 'empty_allowed'; domain: Domain;
  rules?: { kind: string; message: string; variables?: string[] }[];
  evidence: { file: string; line: number }[];
}
export interface Entry {
  id: string; type: 'lxc'; slug: string; title: string; description: string;
  tags: string[]; cpu: number | null; ram: number | null; disk: number | null;
  port: number | string | null; flags: Record<string, boolean>; url: string;
}
export interface Detail extends Entry {
  schema_version: 1; notes_markdown: string; links: { repo: string | null; site: string | null };
  execution_context: string; variables: Descriptor[];
  source: { path: string; artifact_path: string; sha256: string };
  compatibility?: Compatibility;
}
export interface Manifest {
  schema_version: 1; revision: string; generated_at: string;
  counts: { scripts: number; lxc: number; tags: number };
  artifacts: { path: string; sha256: string }[];
  mirrors: Record<string, { url: string }>; site_url?: string | null;
}
export class ToolError extends Error {
  constructor(public code: string, message: string) { super(message); }
}
export class Lru<T> {
  private entries = new Map<string, { value: T; bytes: number }>();
  private bytes = 0;
  constructor(private maxEntries = 64, private maxBytes = 4 * 1024 * 1024) {}
  get(key: string): T | undefined {
    const item = this.entries.get(key);
    if (!item) return;
    this.entries.delete(key); this.entries.set(key, item); return item.value;
  }
  set(key: string, value: T, bytes: number) {
    const prior = this.entries.get(key);
    if (prior) { this.bytes -= prior.bytes; this.entries.delete(key); }
    if (bytes > this.maxBytes) return;
    this.entries.set(key, { value, bytes }); this.bytes += bytes;
    while (this.entries.size > this.maxEntries || this.bytes > this.maxBytes) {
      const oldest = this.entries.keys().next().value!;
      this.bytes -= this.entries.get(oldest)!.bytes; this.entries.delete(oldest);
    }
  }
}
export async function sha256(bytes: Uint8Array): Promise<string> {
  const hash = await crypto.subtle.digest('SHA-256', bytes as BufferSource);
  return [...new Uint8Array(hash)].map(b => b.toString(16).padStart(2, '0')).join('');
}
export class Artifacts {
  private cached?: { manifest: Manifest; expires: number };
  private files = new Lru<string>();
  private prepared?: { key: string; value: SearchIndex<Entry> };
  constructor(public base: string, private fetcher: typeof fetch = fetch, private now = Date.now) {
    this.base = base.replace(/\/+$/, '');
  }
  async manifest(): Promise<Manifest> {
    if (this.cached && this.cached.expires > this.now()) return this.cached.manifest;
    // Pending I/O stays in this request. Only fully consumed plain values are
    // published across requests; a shared pending Promise loses celld ownership.
    try {
        const response = await this.fetcher(`${this.base}/agent/v1/manifest.json`);
        if (!response.ok) throw new Error();
        const manifest = await response.json() as Manifest;
        if (manifest.schema_version !== 1 || !/^[a-f0-9]{16}$/.test(manifest.revision) || !Array.isArray(manifest.artifacts)) throw new Error();
        this.cached = { manifest, expires: this.now() + 300_000 };
        return manifest;
    } catch { throw new ToolError('upstream_unavailable', 'Cannot load the artifact manifest. Retry later.'); }
  }
  async revision(requested?: string): Promise<Manifest> {
    const manifest = await this.manifest();
    if (requested && requested !== manifest.revision) throw new ToolError('revision_unavailable', 'This revision is no longer published. Restart pagination.');
    return manifest;
  }
  async text(manifest: Manifest, path: string): Promise<string> {
    const record = manifest.artifacts.find(a => a.path === path);
    if (!record) throw new ToolError('revision_unavailable', 'Artifact is not published in this revision.');
    const key = `${path}:${record.sha256}`;
    const cached = this.files.get(key);
    if (cached !== undefined) return cached;
    try {
      const response = await this.fetcher(`${this.base}/${path}`);
      if (response.status === 404 || response.status === 410) throw new ToolError('revision_unavailable', 'This revision is no longer published. Restart the request.');
      if (!response.ok) throw new Error();
      const bytes = new Uint8Array(await response.arrayBuffer());
      if (await sha256(bytes) !== record.sha256) throw new Error();
      const text = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(bytes);
      this.files.set(key, text, bytes.length); return text;
    } catch (error) {
      if (error instanceof ToolError) throw error;
      throw new ToolError('upstream_unavailable', 'Artifact download or SHA256 verification failed. Retry later.');
    }
  }
  async json<T>(manifest: Manifest, relative: string): Promise<T> {
    const text = await this.text(manifest, `agent/v1/${manifest.revision}/${relative}`);
    try { return JSON.parse(text) as T; }
    catch { throw new ToolError('upstream_unavailable', 'Artifact JSON is invalid.'); }
  }
  async detail(manifest: Manifest, slug: string): Promise<Detail> {
    if (!manifest.artifacts.some(a => a.path === `agent/v1/${manifest.revision}/scripts/lxc/${slug}.json`)) throw new ToolError('script_not_found', 'Unknown LXC slug. Use search_scripts first.');
    return this.json<Detail>(manifest, `scripts/lxc/${slug}.json`);
  }
  async searchIndex(manifest: Manifest): Promise<SearchIndex<Entry>> {
    const path = `agent/v1/${manifest.revision}/index.json`;
    const key = `${path}:${manifest.artifacts.find(a => a.path === path)?.sha256}`;
    if (this.prepared?.key === key) return this.prepared.value;
    const index = await this.json<{ scripts: Entry[]; tag_aliases?: TagAliases }>(manifest, 'index.json');
    // Another independent miss may already have published this completed value.
    if (this.prepared?.key === key) return this.prepared.value;
    const value = prepareSearch(index.scripts, index.tag_aliases);
    this.prepared = { key, value };
    return value;
  }
}
