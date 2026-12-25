// Plain read workflows, independent of MCP/Worker transport and schemas.
import { Artifacts, ToolError, type DeploymentSection } from './data';
import { assertCursorScope, decodeCursor, searchSummary, windowPage } from './catalogue';
import { canonicalTags, compare, queryWords, runSearch, SEARCH_VERSION } from './search';
import { buildCommand } from './command';
import { GitRefs } from './git-refs';
import { resultSize, RESULT_BUDGET } from './results';
import { fitProse, type ProseField } from './prose';
import { projectCompatibility, projectFlags, projectVariables } from './projection';
import { deploymentPlan, deploymentSummary, sectionContents, sectionPage, variableScope } from './deployment';

interface PageInput { revision?: string; cursor?: string; limit: number }
interface Identity { slug: string; revision?: string }
export class Queries {
  constructor(private data: Artifacts, private git: GitRefs) {}
  private async window(args: Pick<PageInput, 'cursor' | 'revision'>, scope?: string) {
    const cursor = decodeCursor(args.cursor, scope);
    const manifest = await this.data.revision(args.revision ?? cursor?.revision);
    if (cursor && cursor.revision !== manifest.revision) throw new ToolError('revision_unavailable', 'Cursor revision no longer matches. Restart pagination.');
    return { manifest, cursor, offset: cursor?.offset ?? 0 };
  }
  async search(args: PageInput & { query?: string; tags?: string[] }) {
    const { manifest, cursor, offset } = await this.window(args);
    const index = await this.data.searchIndex(manifest);
    const scope = JSON.stringify(['search', SEARCH_VERSION, queryWords(args.query), canonicalTags(args.tags ?? [], index.aliases)]);
    assertCursorScope(cursor, scope);
    const found = runSearch(index, args.query, args.tags);
    const extra: { suggestions?: typeof found.suggestions; guidance?: string } = found.items.length ? {} : { suggestions: found.suggestions, guidance: found.guidance };
    const items = found.hits.map(({ entry, matched }) => ({ ...searchSummary(entry), matched }));
    return windowPage(items, offset, args.limit, manifest.revision, scope, (rows, pagination, recover) => {
      const output = { ...extra, ...(found.warnings.length ? { warnings: found.warnings } : {}), items: rows.map(row => ({ ...row })), total: items.length, ...pagination };
      return fitProse(output, recover ? output.items.map((row, i) => ({ object: row, key: 'title', field: `items/${i}/title`,
        follow_up: { tool: 'get_script', args: { type: 'lxc', slug: row.slug, revision: manifest.revision, field: '/title' } } })) : []);
    });
  }
  async tags(args: PageInput & { prefix?: string }) {
    const prefix = args.prefix?.trim().toLowerCase() ?? '';
    const scope = JSON.stringify(['tags', prefix]);
    const { manifest, offset } = await this.window(args, scope);
    const tags = Object.entries(await this.data.tags(manifest)).filter(([tag]) => tag.startsWith(prefix)).sort(([a], [b]) => compare(a, b));
    return windowPage(tags, offset, args.limit, manifest.revision, scope, rows => ({ tags: Object.fromEntries(rows), total: tags.length }));
  }
  async script(args: Identity & { field?: string; offset?: number; length?: number; section?: DeploymentSection; cursor?: string; limit?: number; include_evidence?: boolean }) {
    if (args.section && (args.field !== undefined || args.offset !== undefined || args.length !== undefined)) throw new ToolError('invalid_value', 'section paging and field/offset/length reads are mutually exclusive.');
    if (!args.section && (args.cursor !== undefined || args.limit !== undefined || args.include_evidence !== undefined)) throw new ToolError('invalid_value', 'cursor, limit and include_evidence require section.');
    const scope = JSON.stringify(['deployment', args.slug, args.section, args.include_evidence ?? false]);
    const { manifest, offset } = await this.window(args, scope), detail = await this.data.detail(manifest, args.slug);
    if (args.section) {
      const deployment = detail.deployment;
      const reference = args.section === 'framework' ? deployment?.framework : deployment?.sections[args.section];
      if (!reference) return { section: args.section, authored_status: deployment?.authored.status ?? 'not_authored', items: [], total: 0, next_cursor: null, revision: manifest.revision };
      const document = args.section === 'framework' ? await this.data.framework(manifest) : await this.data.deploymentSection(manifest, args.slug, args.section);
      const contents = sectionContents(document);
      if ('total' in reference && contents.items.length !== reference.total) throw new ToolError('upstream_unavailable', 'Deployment section count disagrees with the script detail.');
      return windowPage(contents.items, offset, args.limit ?? 100, manifest.revision, scope, rows => ({ section: args.section,
        ...sectionPage(rows, contents.context, contents.evidence, args.include_evidence ?? false), total: contents.items.length }));
    }
    if (args.field !== undefined) {
      // A ranged, lossless recovery route for prose only. No sensitive defaults
      // or arbitrary artifact internals are exposed through this selector.
      if (!/^\/(title|description|notes_markdown|variables\/\d+\/(label|help))$/.test(args.field)) throw new ToolError('invalid_value', 'field must name /title, /description, /notes_markdown or /variables/<index>/label or help.');
      let value: unknown = detail;
      for (const key of args.field.slice(1).split('/')) value = value && typeof value === 'object' && Object.hasOwn(value, key) ? (value as Record<string, unknown>)[key] : undefined;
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
    const { variables, source, flags, compatibility, ...metadata } = detail;
    const scriptVariableNames = variables.filter(v => v.origin === 'script').map(v => v.name);
    const frameworkVariableNames = variables.filter(v => v.origin === 'framework').map(v => v.name);
    const compactCompatibility = projectCompatibility(compatibility);
    const output = { ...metadata, ...projectFlags(flags), deployment: deploymentSummary(detail),
      script_variable_names: scriptVariableNames, framework_variable_names: frameworkVariableNames,
      ...(compactCompatibility ? { compatibility: compactCompatibility } : {}), revision: manifest.revision };
    return fitProse(output, ['description', 'title', 'notes_markdown'].map(key => ({ object: output, key, field: key,
      follow_up: { tool: 'get_script', args: { type: 'lxc', slug: args.slug, revision: manifest.revision, field: `/${key}` } } })));
  }
  async variables(args: Identity & PageInput & { include_dynamic: boolean; include_evidence?: boolean; scope?: 'script' | 'framework' | 'all'; names?: string[] }) {
    const selectedScope = args.scope ?? 'script';
    const names = args.names === undefined ? undefined : [...new Set(args.names)];
    const scope = variableScope(args.slug, selectedScope, names, args.include_dynamic, args.include_evidence ?? false);
    const { manifest, offset } = await this.window(args, scope);
    const detail = await this.data.detail(manifest, args.slug);
    const byName = new Map(detail.variables.map(v => [v.name, v]));
    if (names?.some(name => !byName.has(name))) throw new ToolError('unknown_variable', 'Unknown variable names in names. Use get_script_variables with scope="all" to discover accepted names. No descriptors returned.');
    const selected = names ? names.map(name => byName.get(name)!) : detail.variables.filter(v => selectedScope === 'all' || v.origin === selectedScope);
    const frameworkNames = !names && selectedScope === 'script' ? detail.variables.filter(v => v.origin === 'framework').map(v => v.name) : [];
    const dynamic = args.include_dynamic ? await this.git.suggestions(detail.variables) : undefined;
    const compatibility = args.include_evidence ? detail.compatibility : undefined;
    // One cursor walks descriptors then inherited names. This bounds name-only
    // discovery too, without dropping names or inventing a second page stream.
    const rows = [...selected.map(variable => ({ variable })), ...frameworkNames.map(name => ({ name }))];
    return windowPage(rows, offset, args.limit, manifest.revision, scope, (rows, pagination, recover) => {
      const { items, rules } = projectVariables(rows.flatMap(row => 'variable' in row ? [row.variable] : []), args.include_evidence);
      const prose: ProseField[] = [];
      items.forEach(item => {
        const v = detail.variables.find(v => v.name === item.name)!;
        for (const key of ['help', 'label']) prose.push({ object: item, key, field: `${v.name}/${key}`,
          follow_up: { tool: 'get_script', args: { type: 'lxc', slug: args.slug, revision: manifest.revision, field: `/variables/${detail.variables.indexOf(v)}/${key}` } } });
      });
      const output = { items, total: selected.length, rules,
        ...(frameworkNames.length ? { framework_names: rows.flatMap(row => 'name' in row ? [row.name] : []), framework_total: frameworkNames.length } : {}),
        ...(compatibility ? { compatibility } : {}), ...(dynamic ? { dynamic } : {}), ...pagination };
      return fitProse(output, recover ? prose : []);
    });
  }
  async command(args: Identity & { mirror?: string; values: Record<string, string>; include_details?: boolean }) {
    const manifest = await this.data.revision(args.revision);
    return buildCommand(await this.data.detail(manifest, args.slug), manifest, args.mirror, args.values, args.include_details);
  }
  async plan(args: Identity & { mirror?: string; values: Record<string, string>; include_details?: boolean }) {
    const manifest = await this.data.revision(args.revision);
    return deploymentPlan(await this.data.detail(manifest, args.slug), manifest, args.mirror, args.values, args.include_details);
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
