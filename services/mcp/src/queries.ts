// Plain read workflows, independent of MCP/Worker transport and schemas.
import { Artifacts, ToolError, type Entry } from './data';
import { decodeCursor, page, search, summary } from './catalogue';
import { buildCommand } from './command';
import { GitRefs } from './git-refs';
import { resultSize, RESULT_BUDGET } from './results';

interface PageInput { revision?: string; cursor?: string; limit: number }
interface Identity { slug: string; revision?: string }
export class Queries {
  constructor(private data: Artifacts, private git: GitRefs) {}
  private async window(args: PageInput, scope: string) {
    const cursor = decodeCursor(args.cursor, scope);
    const manifest = await this.data.revision(args.revision ?? cursor?.revision);
    if (cursor && cursor.revision !== manifest.revision) throw new ToolError('revision_unavailable', 'Cursor revision no longer matches. Restart pagination.');
    return { manifest, offset: cursor?.offset ?? 0 };
  }
  async search(args: PageInput & { query?: string; tags?: string[] }) {
    const scope = JSON.stringify(['search', args.query ?? '', [...(args.tags ?? [])].sort()]);
    const { manifest, offset } = await this.window(args, scope);
    const index = await this.data.json<{ scripts: Entry[] }>(manifest, 'index.json');
    return page(search(index.scripts, args.query, args.tags).map(summary), offset, args.limit, manifest.revision, scope);
  }
  async tags(args: PageInput & { prefix?: string }) {
    const scope = JSON.stringify(['tags', args.prefix ?? '']);
    const { manifest, offset } = await this.window(args, scope);
    const tags = await this.data.json<Record<string, number>>(manifest, 'tags.json');
    return page(Object.entries(tags).filter(([tag]) => tag.startsWith(args.prefix ?? '')).sort(([a], [b]) => a.localeCompare(b)).map(([tag, count]) => ({ tag, count })), offset, args.limit, manifest.revision, scope);
  }
  async script(args: Identity) {
    const manifest = await this.data.revision(args.revision), detail = await this.data.detail(manifest, args.slug);
    const { variables, source, ...metadata } = detail;
    return { ...metadata, variable_names: variables.map(v => v.name), revision: manifest.revision };
  }
  async variables(args: Identity & PageInput & { include_dynamic: boolean }) {
    const scope = JSON.stringify(['variables', args.slug, args.include_dynamic]);
    const { manifest, offset } = await this.window(args, scope);
    const detail = await this.data.detail(manifest, args.slug);
    const dynamic = args.include_dynamic ? await this.git.suggestions(detail.variables) : undefined;
    const variables = detail.variables.map(v => {
      if (dynamic?.status !== 'available' || v.domain.kind !== 'git_ref') return v;
      const suggestions = v.name === 'var_lxc_git_tag' ? dynamic.tags : v.name === 'var_lxc_git_branch' ? dynamic.branches : undefined;
      return suggestions ? { ...v, domain: { ...v.domain, suggestions } } : v;
    });
    return page(variables, offset, args.limit, manifest.revision, scope, dynamic ? { dynamic: { status: dynamic.status } } : {});
  }
  async command(args: Identity & { mirror: 'github' | 'codeberg'; values: Record<string, string> }) {
    const manifest = await this.data.revision(args.revision);
    return buildCommand(await this.data.detail(manifest, args.slug), manifest, args.mirror, args.values);
  }
  async source(args: Identity & { offset: number; length: number }) {
    const manifest = await this.data.revision(args.revision), detail = await this.data.detail(manifest, args.slug);
    const path = `agent/v1/${manifest.revision}/${detail.source.artifact_path}`;
    if (manifest.artifacts.find(a => a.path === path)?.sha256 !== detail.source.sha256) throw new ToolError('upstream_unavailable', 'Source hashes disagree.');
    const source = Array.from(await this.data.text(manifest, path));
    let count = Math.min(args.length, Math.max(0, source.length - args.offset));
    for (;;) {
      const output = { text: source.slice(args.offset, args.offset + count).join(''), total_chars: source.length,
        next_offset: args.offset + count < source.length ? args.offset + count : null, sha256: detail.source.sha256, source_url: `${this.data.base}/${path}`, revision: manifest.revision };
      if (resultSize(output) <= RESULT_BUDGET) return output;
      if (count === 0) throw new ToolError('result_too_large', 'Source metadata exceeds the response budget.');
      count = Math.floor(count / 2);
    }
  }
}
