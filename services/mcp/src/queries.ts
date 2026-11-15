// Plain read workflows, independent of MCP/Worker transport and schemas.
import { Artifacts, ToolError } from './data';
import { decodeCursor, page, summary } from './catalogue';
import { canonicalTags, compare, queryWords, runSearch, SEARCH_VERSION } from './search';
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
    const manifest = await this.data.revision(args.revision);
    const index = await this.data.searchIndex(manifest);
    const scope = JSON.stringify(['search', SEARCH_VERSION, queryWords(args.query), canonicalTags(args.tags ?? [], index.aliases)]);
    const cursor = decodeCursor(args.cursor, scope);
    if (cursor && cursor.revision !== manifest.revision) throw new ToolError('revision_unavailable', 'Cursor revision no longer matches. Restart pagination.');
    const offset = cursor?.offset ?? 0;
    const found = runSearch(index, args.query, args.tags);
    const extra: Record<string, unknown> = found.items.length ? {} : { suggestions: found.suggestions, guidance: found.guidance };
    // Guidance shares the existing byte budget, never an additional response.
    while (found.suggestions.length && resultSize({ ...extra, items: [], total: 0, next_cursor: null, revision: manifest.revision }) > RESULT_BUDGET) found.suggestions.pop();
    return page(found.items.map(summary), offset, args.limit, manifest.revision, scope, extra);
  }
  async tags(args: PageInput & { prefix?: string }) {
    const prefix = args.prefix?.trim().toLowerCase() ?? '';
    const scope = JSON.stringify(['tags', prefix]);
    const { manifest, offset } = await this.window(args, scope);
    const tags = await this.data.json<Record<string, number>>(manifest, 'tags.json');
    return page(Object.entries(tags).filter(([tag]) => tag.startsWith(prefix)).sort(([a], [b]) => compare(a, b)).map(([tag, count]) => ({ tag, count })), offset, args.limit, manifest.revision, scope);
  }
  async script(args: Identity) {
    const manifest = await this.data.revision(args.revision), detail = await this.data.detail(manifest, args.slug);
    const { variables, source, ...metadata } = detail;
    return { ...metadata, variable_names: variables.map(v => v.name), revision: manifest.revision };
  }
  async variables(args: Identity & PageInput & { include_dynamic: boolean; include_evidence?: boolean }) {
    const scope = JSON.stringify(['variables', args.slug, args.include_dynamic, args.include_evidence ?? false]);
    const { manifest, offset } = await this.window(args, scope);
    const detail = await this.data.detail(manifest, args.slug);
    const dynamic = args.include_dynamic ? await this.git.suggestions(detail.variables) : undefined;
    const rules: NonNullable<typeof detail.variables[number]['rules']> = [];
    const variables = detail.variables.map(v => {
      const references = (v.rules ?? []).map(rule => {
        let i = rules.findIndex(r => JSON.stringify(r) === JSON.stringify(rule));
        if (i < 0) { i = rules.length; rules.push(rule); }
        return `rule-${i + 1}`;
      });
      return { name: v.name, label: v.label, ...(v.help !== null ? { help: v.help } : {}),
        // The shell operator already states the empty-input behavior. Keep an
        // explicit semantic only when no operator can convey it.
        default: { ...v.default, ...(!v.default.operator ? { empty_semantics: v.empty_semantics } : {}) }, domain: v.domain,
        ...(v.sensitive ? { sensitive: true } : {}), ...(references.length ? { rules: references } : {}),
        ...(args.include_evidence ? { origin: v.origin, evidence: v.evidence } : {}) };
    });
    const compatibility = detail.compatibility && (args.include_evidence ? detail.compatibility : {
      declared_target: detail.compatibility.declared_target,
      package_managers: [...new Map(detail.compatibility.package_managers.map(({ evidence, ...fact }) => [JSON.stringify(fact), fact])).values()],
      requirements: detail.compatibility.requirements.map(({ evidence, ...requirement }) => requirement)
    });
    return page(variables, offset, args.limit, manifest.revision, scope, {
      rules: rules.map((rule, i) => ({ id: `rule-${i + 1}`, ...rule })),
      ...(compatibility ? { compatibility } : {}), ...(dynamic ? { dynamic } : {})
    });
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
        next_offset: args.offset + count < source.length ? args.offset + count : null, sha256: detail.source.sha256,
        source_url: manifest.site_url ? `${manifest.site_url.replace(/\/+$/, '')}/${path}` : null, revision: manifest.revision };
      if (resultSize(output) <= RESULT_BUDGET) return output;
      if (count === 0) throw new ToolError('result_too_large', 'Source metadata exceeds the response budget.');
      count = Math.floor(count / 2);
    }
  }
}
