import type { ZodType } from 'zod';
import { artifactSchemas, manifestSchema, type Detail, type Entry, type Manifest } from './artifact-schema';
import { deploymentSectionSchemas, frameworkSchema, type DeploymentSection, type SectionDocument } from './deployment-artifact-schema';
import { deploymentPath, frameworkPath, indexPath, scriptPath, tagsPath } from './artifact-publication';
import { prepareSearch, type SearchIndex } from './search';
import { FetchStatusError, withBoundedFetch } from './bounded-fetch';
export type { Compatibility, Descriptor, Detail, Domain, Entry, Evidence, Manifest } from './artifact-schema';
export type { DeploymentSection, FrameworkDocument, JsonObject, SectionDocument } from './deployment-artifact-schema';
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
const ARTIFACT_DEADLINE_MS = 5000;
const MAX_ARTIFACT_BYTES = 4 * 1024 * 1024;

export class Artifacts {
  private cached?: { manifest: Manifest; expires: number };
  private startedGeneration = 0;
  private publishedGeneration = 0;
  private files = new Lru<string>();
  private prepared?: { key: string; value: SearchIndex<Entry> };
  constructor(public base: string, private fetcher: typeof fetch = fetch, private now = Date.now) {
    this.base = base.replace(/\/+$/, '');
  }
  private cachedManifest(): Manifest | undefined {
    if (this.cached && this.cached.expires > this.now()) return this.cached.manifest;
  }
  async manifest(timeoutMs?: number): Promise<Manifest> {
    return this.cachedManifest() ?? this.refreshManifest(timeoutMs);
  }
  private async refreshManifest(timeoutMs = ARTIFACT_DEADLINE_MS): Promise<Manifest> {
    // Pending I/O stays in this request. Only fully consumed plain values are
    // published across requests; a shared pending Promise loses celld ownership.
    const generation = ++this.startedGeneration;
    try {
      const bytes = await this.download('agent/v1/manifest.json', timeoutMs);
      const manifest = manifestSchema.parse(JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes)));
      this.publishManifest(generation, manifest);
      return manifest;
    } catch { throw new ToolError('upstream_unavailable', 'Cannot load the artifact manifest. Retry later.'); }
  }
  private download(path: string, timeoutMs = ARTIFACT_DEADLINE_MS) {
    return withBoundedFetch(this.fetcher, timeoutMs, MAX_ARTIFACT_BYTES, read => read(`${this.base}/${path}`));
  }
  private publishManifest(generation: number, manifest: Manifest) {
    // Keep the watermark even when artifact eviction clears the cached value.
    if (generation <= this.publishedGeneration) return;
    this.publishedGeneration = generation;
    this.cached = { manifest, expires: this.now() + 300_000 };
  }
  async revision(requested?: string): Promise<Manifest> {
    const cached = this.cachedManifest();
    // Revisions are hashes, so a mismatch can mean that the cache is behind.
    const manifest = cached && (!requested || requested === cached.revision) ? cached : await this.refreshManifest();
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
      const bytes = await this.download(path);
      if (await sha256(bytes) !== record.sha256) throw new Error();
      const text = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(bytes);
      this.files.set(key, text, bytes.length); return text;
    } catch (error) {
      if (error instanceof FetchStatusError && (error.status === 404 || error.status === 410)) {
        // Overlapping cold reads can hold separate copies of one revision.
        // Evict only if the cached revision lists the same missing bytes.
        const current = this.cached?.manifest;
        if (current?.revision === manifest.revision && current.artifacts.some(a => a.path === path && a.sha256 === record.sha256)) this.cached = undefined;
        throw new ToolError('revision_unavailable', 'This revision is no longer published. Restart the request.');
      }
      throw new ToolError('upstream_unavailable', 'Artifact download or SHA256 verification failed. Retry later.');
    }
  }
  private async json<T>(manifest: Manifest, relative: string, schema: ZodType<T>): Promise<T> {
    const text = await this.text(manifest, `agent/v1/${manifest.revision}/${relative}`);
    try { return schema.parse(JSON.parse(text)); }
    catch { throw new ToolError('upstream_unavailable', 'Artifact JSON is invalid.'); }
  }
  async detail(manifest: Manifest, slug: string): Promise<Detail> {
    const path = scriptPath(slug);
    if (!manifest.artifacts.some(a => a.path === `agent/v1/${manifest.revision}/${path}`)) throw new ToolError('script_not_found', 'Unknown LXC slug. Use search_scripts first.');
    const detail = await this.json(manifest, path, artifactSchemas.detail);
    if (detail.slug !== slug) throw new ToolError('upstream_unavailable', 'Artifact script identity does not match its path.');
    return detail;
  }
  async tags(manifest: Manifest): Promise<Record<string, number>> {
    return this.json(manifest, tagsPath, artifactSchemas.tags);
  }
  async framework(manifest: Manifest) {
    return this.json(manifest, frameworkPath, frameworkSchema);
  }
  async deploymentSection(manifest: Manifest, slug: string, section: Exclude<DeploymentSection, 'framework'>) {
    return this.json<SectionDocument>(manifest, deploymentPath(slug, section), deploymentSectionSchemas[section]);
  }
  async searchIndex(manifest: Manifest): Promise<SearchIndex<Entry>> {
    const path = `agent/v1/${manifest.revision}/${indexPath}`;
    const key = `${path}:${manifest.artifacts.find(a => a.path === path)?.sha256}`;
    if (this.prepared?.key === key) return this.prepared.value;
    const index = await this.json(manifest, indexPath, artifactSchemas.index);
    // Another independent miss may already have published this completed value.
    if (this.prepared?.key === key) return this.prepared.value;
    const value = prepareSearch(index.scripts, index.tag_aliases);
    this.prepared = { key, value };
    return value;
  }
}
