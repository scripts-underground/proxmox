# LXC agent artifacts

`ruby tools/agent-artifacts.rb OUT [--site-url URL]` publishes the read-only
contract under `OUT/agent/v1/`. The Jekyll post_write hook uses the same entry
point, with `site.dest` and Jekyll's public URL (including `baseurl`). No shell defaults are evaluated.

## Wire format

| # | File | Shape |
|---|---|---|
| 1 | `manifest.json` | `schema_version`, `revision`, `generated_at`, `counts`, `artifacts`, `mirrors`, `site_url` |
| 2 | `<revision>/index.json` | `{schema_version: 1, tag_aliases: {...}, scripts: [...]}`; LXC only, no serialized search tokens |
| 3 | `<revision>/tags.json` | Object mapping tag names to script counts |
| 4 | `<revision>/scripts/lxc/<slug>.json` | Index fields plus notes, links, context, variables, compatibility facts and source descriptor |
| 5 | `<revision>/source/lxc/<slug>.sh` | Exact original script bytes |
| 6 | `<revision>/schema/{manifest,index,tags,script}.json` | Hashed JSON Schema draft-07 contracts; also available at stable `schema/` URLs |

Manifest artifact paths are relative to the site root, with SHA256 of the
exact bytes. The manifest does not hash itself. A detail's `source.path` is the
repository path; `source.artifact_path` is relative to its revision directory.
The raw shell source is not JSON and has no JSON Schema; its source descriptor
and hash are covered by the detail schema and manifest.

The revision is the first 16 hexadecimal characters of SHA256 over compact
JSON containing sorted logical artifact paths and their hashes, including
schemas. Logical paths do not include the revision. No generated timestamp
enters that calculation. Identical inputs produce identical artifacts except
the manifest's protocol timestamp, `generated_at`.
The writer skips byte-identical files and atomically replaces changed files,
publishing the manifest after its revisioned files and the public schema aliases.

## Variable contract

`lxc-variables.yml` separates reviewed default-mode framework inputs, named
git conventions, per-script annotations, compatibility requirements and excluded declarations. Each
reviewed entry cites source lines. Script self-defaults replace framework
defaults, never framework domains. Script annotations can refine a convention
(for example Strata requires a full lowercase commit). Unannotated declared
`var_lxc_*` names alone fall back to `{kind: "string"}`, their own name as
label and `help: null`. Unknown non-LXC names fail rather than inventing help.

Values and literal defaults are strings, including integers and boolean-like
enums. Domains use `enum`, `integer`, `string`, `git_repo`, `git_ref` or
`commit`; optional facets are `min`, `max`, `pattern`, `max_length`,
`allow_empty`, `suggestions`, `format`, `unit`, `bounds_scope` and `example`.
Integer min/max accept exact JSON integers or decimal strings, so signed 64-bit
bounds never round in JavaScript. Resource bounds distinguish current framework
config-file policy from consumer arithmetic representation, not host capacity.
Patterns use portable anchored
regular expressions. `format` can be `ipv4`, `ipv4_network` (dhcp, CIDR or
start/end CIDR range), or `absolute_path` (normalized, absolute, non-root,
no controls). Physical path access, host inventories, hardware, available
OS/version templates and application-specific cross-field constraints still
require the target host/installer; a syntactic domain check does not prove
that an installation will succeed.

Defaults are `literal`, `expression`, `host_derived` or `none`. An expression's
value preserves the original unevaluated assignment; it is not a resolved
effective value. `operator: ":-"` means empty input uses the default;
`operator: "-"` permits empty input. A sensitive input such as `var_pw` must
be rejected by command builders, never echoed into a command. Configure it
locally on the Proxmox host rather than supplying a real secret to an agent.

Git convention rules describe commit > tag > branch selection; only declared
convention variables are exposed for a given script. OS version availability
comes from the target host's pveam catalogue, not a fixed version allowlist.
`var_ns` and legacy `var_storage` are full pct option strings on the default
path, not bare IP/storage values. `var_storage` denotes a searchdomain option;
container placement uses `var_container_storage`.

## Catalogue ownership and validation

Descriptions come from `scripts.json`, whose sole extractor is
`tools/regen-scripts-json.rb`; notes retain the Markdown body. Script AST literal
defaults own CPU/RAM/disk. Generation fails on disagreement with frontmatter or
catalogue rather than publishing contradictory resource values.

`tags.yml` maps legacy IDs under `aliases:` to a canonical ID (string) or multiple
IDs (array, combined with AND). Generation rejects alias keys and IDs outside
`^[a-z0-9]+(-[a-z0-9]+)*$` in LXC source/catalogue tags, without silently rewriting
source. Other collections are not yet validated. The map is published once in
index.json for MCP filters; the pure ESM search module owns runtime token
preparation and ranking.

Each detail's `compatibility` records its AST-declared OS/version pair and
direct package-manager command spans in `install_script`, with citations.
Commands are negative constraints, not inferred support lists. Explicit Strata,
Frigate and Kosmozoo guards are reviewed registry annotations. MCP rejects
proved conflicts and warns on other nondefault, unverified targets.

Generator tests: `ruby tools/agent/artifacts_test.rb`, inside the project's
authorized execution guest/container with disk-backed `TMPDIR` set.
