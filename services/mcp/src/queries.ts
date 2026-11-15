// Plain read workflows, independent of MCP/Worker transport and schemas.
import { Artifacts, ToolError } from './data';
import { decodeCursor, page, summary, windowPage } from './catalogue';
import { canonicalTags, compare, queryWords, runSearch, SEARCH_VERSION } from './search';
import { buildCommand } from './command';
import { GitRefs } from './git-refs';
import { resultSize, RESULT_BUDGET } from './results';
import { fitProse, type ProseField } from './prose';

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
    const extra: { suggestions?: typeof found.suggestions; guidance?: string } = found.items.length ? {} : { suggestions: found.suggestions, guidance: found.guidance };
    const items = found.items.map(entry => summary(entry, manifest.revision));
    return windowPage(items, offset, args.limit, manifest.revision, scope, (rows, pagination, recover) => {
      const output = { ...extra, items: rows.map(row => ({ ...row })), total: items.length, ...pagination };
      return fitProse(output, recover ? output.items.map((row, i) => ({ object: row, key: 'title', field: `items/${i}/title`,
        follow_up: { tool: 'get_script', args: { type: 'lxc', slug: row.slug, revision: manifest.revision, field: '/title' } } })) : []);
    });
  }
  async tags(args: PageInput & { prefix?: string }) {
    const prefix = args.prefix?.trim().toLowerCase() ?? '';
    const scope = JSON.stringify(['tags', prefix]);
    const { manifest, offset } = await this.window(args, scope);
    const tags = await this.data.json<Record<string, number>>(manifest, 'tags.json');
    return page(Object.entries(tags).filter(([tag]) => tag.startsWith(prefix)).sort(([a], [b]) => compare(a, b)).map(([tag, count]) => ({ tag, count })), offset, args.limit, manifest.revision, scope);
  }
  async script(args: Identity & { field?: string; offset?: number; length?: number }) {
    const manifest = await this.data.revision(args.revision), detail = await this.data.detail(manifest, args.slug);
    if (args.field !== undefined) {
      // A ranged, lossless recovery route for prose only. No sensitive defaults
      // or arbitrary artifact internals are exposed through this selector.
      if (!/^\/(title|description|notes_markdown|variables\/\d+\/(label|help))$/.test(args.field)) throw new ToolError('invalid_value', 'field must name /title, /description, /notes_markdown or /variables/<index>/label or help.');
      let value: unknown = detail;
      for (const key of args.field.slice(1).split('/')) value = value && typeof value === 'object' ? (value as Record<string, unknown>)[key] : undefined;
      if (typeof value !== 'string') throw new ToolError('invalid_value', 'Requested prose field is absent or is not text.');
      const chars = Array.from(value), offset = args.offset ?? 0;
      let count = Math.min(args.length ?? 8000, Math.max(0, chars.length - offset));
      for (;;) {
        const output = { field: args.field, text: chars.slice(offset, offset + count).join(''), total_chars: chars.length,
          next_offset: offset + count < chars.length ? offset + count : null, revision: manifest.revision };
        if (resultSize(output) <= RESULT_BUDGET) return output;
        if (!count) throw new ToolError('result_too_large', 'Prose metadata exceeds the response budget.');
        count = Math.floor(count / 2);
      }
    }
    if (args.offset !== undefined || args.length !== undefined) throw new ToolError('invalid_value', 'offset and length require field.');
    const { variables, source, ...metadata } = detail;
    const output = { ...metadata, variable_names: variables.map(v => v.name), revision: manifest.revision };
    return fitProse(output, ['description', 'title', 'notes_markdown'].map(key => ({ object: output, key, field: key,
      follow_up: { tool: 'get_script', args: { type: 'lxc', slug: args.slug, revision: manifest.revision, field: `/${key}` } } })));
  }
  async variables(args: Identity & PageInput & { include_dynamic: boolean; include_evidence?: boolean; scope?: 'script' | 'framework' | 'all'; names?: string[] }) {
    const selectedScope = args.scope ?? 'script';
    const names = args.names === undefined ? undefined : [...new Set(args.names)];
    const scope = JSON.stringify(['variables', args.slug, selectedScope, names, args.include_dynamic, args.include_evidence ?? false]);
    const { manifest, offset } = await this.window(args, scope);
    const detail = await this.data.detail(manifest, args.slug);
    const byName = new Map(detail.variables.map(v => [v.name, v]));
    if (names?.some(name => !byName.has(name))) throw new ToolError('unknown_variable', 'Unknown variable names in names. Use get_script_variables with scope="all" to discover accepted names. No descriptors returned.');
    const selected = names ? names.map(name => byName.get(name)!) : detail.variables.filter(v => selectedScope === 'all' || v.origin === selectedScope);
    const frameworkNames = !names && selectedScope === 'script' ? detail.variables.filter(v => v.origin === 'framework').map(v => v.name) : [];
    const dynamic = args.include_dynamic ? await this.git.suggestions(detail.variables) : undefined;
    const compatibility = detail.compatibility && (args.include_evidence ? detail.compatibility : {
      declared_target: detail.compatibility.declared_target,
      package_managers: [...new Map(detail.compatibility.package_managers.map(({ evidence, ...fact }) => [JSON.stringify(fact), fact])).values()],
      requirements: detail.compatibility.requirements.map(({ evidence, ...requirement }) => requirement)
    });
    // One cursor walks descriptors then inherited names. This bounds name-only
    // discovery too, without dropping names or inventing a second page stream.
    const rows = [...selected.map(variable => ({ variable })), ...frameworkNames.map(name => ({ name }))];
    return windowPage(rows, offset, args.limit, manifest.revision, scope, (rows, pagination, recover) => {
      const rules: NonNullable<typeof detail.variables[number]['rules']> = [], prose: ProseField[] = [];
      const items = rows.flatMap(row => {
        if (!('variable' in row)) return [];
        const v = row.variable;
        const references = (v.rules ?? []).map(rule => {
          let i = rules.findIndex(r => JSON.stringify(r) === JSON.stringify(rule));
          if (i < 0) { i = rules.length; rules.push(rule); }
          return `rule-${i + 1}`;
        });
        const item = { name: v.name, label: v.label, ...(v.help !== null ? { help: v.help } : {}),
          default: { ...v.default, ...(!v.default.operator ? { empty_semantics: v.empty_semantics } : {}) }, domain: v.domain,
          ...(v.sensitive ? { sensitive: true } : {}), ...(references.length ? { rules: references } : {}),
          ...(args.include_evidence ? { origin: v.origin, evidence: v.evidence } : {}) };
        for (const key of ['help', 'label']) prose.push({ object: item, key, field: `${v.name}/${key}`,
          follow_up: { tool: 'get_script', args: { type: 'lxc', slug: args.slug, revision: manifest.revision, field: `/variables/${detail.variables.indexOf(v)}/${key}` } } });
        return [item];
      });
      const output = { items, total: selected.length, rules: rules.map((rule, i) => ({ id: `rule-${i + 1}`, ...rule })),
        ...(frameworkNames.length ? { framework_names: rows.flatMap(row => 'name' in row ? [row.name] : []), framework_total: frameworkNames.length } : {}),
        ...(compatibility ? { compatibility } : {}), ...(dynamic ? { dynamic } : {}), ...pagination };
      return fitProse(output, recover ? prose : []);
    });
  }
  async command(args: Identity & { mirror: 'github' | 'codeberg'; values: Record<string, string>; include_details?: boolean }) {
    const manifest = await this.data.revision(args.revision);
    return buildCommand(await this.data.detail(manifest, args.slug), manifest, args.mirror, args.values, args.include_details);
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
