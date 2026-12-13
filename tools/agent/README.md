# LXC agent artifacts

`ruby tools/agent-artifacts.rb OUT [--site-url URL]` publishes the read-only
contract under `OUT/agent/v1/`. The Jekyll post_write hook uses the same entry
point, with `site.dest` and Jekyll's public URL (including `baseurl`). No shell defaults are evaluated.

After editing an LXC script, regenerate the AST and then the catalogue before
generating artifacts, building the site, or running the generator tests. Run
both commands from the repository root in the authorized execution guest:

```sh
go run -C tools/ast .
ruby tools/regen-scripts-json.rb
```

The GitHub Pages workflow already runs both steps in this order.

The MCP checks workflow runs the worker, agent artifact, and installer helper checks in CI.

## Wire format

| # | File | Shape |
|---|---|---|
| 1 | `manifest.json` | `schema_version`, `revision`, `generated_at`, `counts`, `artifacts`, `mirrors`, `site_url` |
| 2 | `<revision>/index.json` | `{schema_version: 1, tag_aliases: {...}, scripts: [...]}`; LXC only, no serialized search tokens |
| 3 | `<revision>/tags.json` | Object mapping tag names to script counts |
| 4 | `<revision>/scripts/lxc/<slug>.json` | Index fields plus notes, links, context, variables, compatibility, compact deployment summary and source descriptor |
| 5 | `<revision>/source/lxc/<slug>.sh` | Exact original script bytes |
| 6 | `<revision>/framework/lxc.json` | Shared host/guest framework effects, sequence, onboot, SSH semantics, reviewed helper meanings and participating source hashes |
| 7 | `<revision>/deployment/lxc/<slug>/<section>.json` | Ordered `items` for `effects`, `verification` or `persistence`, with evidence and section-level context |
| 8 | `<revision>/schema/{manifest,index,tags,script,deployment-authored,deployment-section,framework-lxc}.json` | Hashed JSON Schema draft-07 contracts; also available at stable `schema/` URLs |

Manifest artifact paths are relative to the site root, with SHA256 of the
exact bytes. The manifest does not hash itself. A detail's `source.path` is the
repository path; `source.artifact_path` is relative to its revision directory.
The raw shell source is not JSON and has no JSON Schema; its source descriptor
and hash are covered by the detail schema and manifest.

The revision is the first 16 hexadecimal characters of SHA256 over compact
JSON containing sorted logical artifact paths and their hashes, including
schemas, plus the sorted map of enabled mirror URLs. Logical paths do not
include the revision. No generated timestamp
enters that calculation. Identical inputs produce identical artifacts except
the manifest's protocol timestamp, `generated_at`.
The writer skips byte-identical files and atomically replaces changed files,
publishing the manifest after its revisioned files and the public schema aliases.

## Variable contract

`lxc-variables.yml` separates reviewed default-mode framework inputs, named
git conventions, per-script annotations, compatibility requirements and excluded declarations. Each
reviewed entry cites exact source anchors. Script self-defaults replace framework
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
ascending CIDR range with matching prefixes and no zero-padded octets),
`absolute_path` (normalized, absolute, non-root, no controls),
`canonical_absolute_path` (also disallows a trailing slash), or
`named_source_list` (unique `name=host[:port]` or `name=folder:/path` entries).
Physical path access, host inventories, hardware, available
OS/version templates and application-specific cross-field constraints still
require the target host/installer; a syntactic domain check does not prove
that an installation will succeed.

Defaults are `literal`, `expression`, `host_derived` or `none`. An expression's
value preserves the original unevaluated assignment; it is not a resolved
effective value. In shell expansion, `operator: ":-"` uses the default when
the variable is unset or empty; `operator: "-"` uses it only when unset.
An explicitly empty value that does not trigger the default must still pass
domain validation. For example, MCP rejects an empty integer unless the
descriptor sets `allow_empty`. A sensitive input such as `var_pw` must be
rejected by command builders, never echoed into a command. Configure it locally
on the Proxmox host rather than supplying a real secret to an agent.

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

`_data/tags.yml` owns canonical tags and maps legacy IDs under `aliases:` to a
canonical ID (string) or multiple IDs (array, combined with AND). Artifact
generation uses the shared catalogue validator to reject aliases and
unregistered tags in LXC metadata and catalogue entries. The alias map is
published once in `index.json` for MCP filters; the pure ESM search module owns
runtime token preparation and ranking.

Each detail's `compatibility` records its AST-declared OS/version pair and
direct package-manager command spans in `install_script`, with citations.
Commands are negative constraints, not inferred support lists. Explicit Strata,
Frigate and Kosmozoo guards are reviewed registry annotations. MCP rejects
proved conflicts and warns on other nondefault, unverified targets.

Domain patterns use a portable Ruby/JavaScript subset: ordinary literals,
simple classes, groups, assertions and greedy or lazy quantifiers. Avoid
engine-specific escapes, flags, class intersections and atomic or possessive
constructs. Generator tests compile each emitted domain pattern with Node
using the MCP runtime's no-flags RegExp settings.

Generator tests: `ruby tools/agent/artifacts_test.rb`, inside the project's
authorized execution guest/container with Node installed and disk-backed
`TMPDIR` set.

## Deployment contract

The normal detail's `deployment` is a compact projection, not the full guidance:
`authored` contains review status/identity, reviewed runtime highlights and
warnings; `observed` contains partial-coverage status and counts by kind;
`framework.artifact_path` references the shared artifact; `sections` maps names to
`{artifact_path, total}`. All paths are relative to the SAME revision directory,
like `source.artifact_path`, and every section/framework file is hashed in the
manifest. Nothing is added to the search index. `conflicts` is explicit; invalid
authored/mechanical cross-checks fail generation rather than overwrite a fact.

| # | Section | Items | Additional context |
|---|---|---|---|
| 1 | `effects` | Authored effects first, then observed command/service candidates, each with distinct `origin` | Coverage/opacity, listeners, review identity, unknowns and notes link |
| 2 | `verification` | Authored declarative probes only | First-run setup, unknowns and notes link |
| 3 | `persistence` | Authored named roots only | Backup consistency, preservation/cleanup guidance, unknowns and notes link |

Every script has an effects section, even if `items` is empty. Verification and
persistence files exist only when authored records exist. An absent frontmatter
`deployment` becomes `authored.status: not_authored`, never "no state/services".
Every observed coverage status is `partial`; there is no `complete: true` claim.

### Structured paging by consumers

These files are arrays for lossless structured paging, not JSON strings to
truncate. Fetch the chosen hash-verified artifact once, page `items` in stored
order, and return the real `total` and continuation offset. Bind consumer cursors
to revision, slug, section and evidence mode. Include section context (especially
backup/cleanup/unknowns) with its related records, and when evidence is requested
return only the reference IDs used by that page/context. Observed facts already
carry inline source references. `framework` resolves the shared file, whose
`effects` can be paged in the same way; `helpers` is keyed by the command name in
each fact's `helper_ref`. No client-provided URL is needed. MCP tool selectors and
wire-budget enforcement are consumer work, not implemented by this generator.

Aim for 1-2 KiB logical JSON for the added normal summary and 6-8 KiB for a
detailed logical page; measure actual dual-channel results against the existing
24 KiB wire bound. Static artifact sizes are not page sizes or publishing limits.
Never drop a record to fit a page or turn a reviewed check into an executed probe.

### Observed source facts

`HookCommands` is the shared byte-span owner for compatibility and effects. It
classifies existing AST `command`/`function-call` tokens within lifecycle hooks
(including the AST's recognized `$STD` command), not text in comments/heredocs.
The smallest enclosing function and the owning lifecycle hook are separate;
their presence does not establish invocation or branch reachability. Host hooks
remain host context. Indirect commands, nested shell strings and unknown helpers
are not expanded. Unknown setup/deploy helpers are named in coverage.

| # | Kind | Meaning |
|---|---|---|
| 1 | `runtime_helper_call` | A call in the small reviewed `helpers.yml` registry (including release/checkout helpers); links to its shared meaning, not a claim of runtime installation |
| 2 | `package_command` | Direct OS/language package-manager command with source arguments; not a resolved package inventory |
| 3 | `service_definition` | Existing AST service candidate; no `required` promotion; a matching recorded heredoc supplies its range, otherwise script-inventory precision and unknown context |
| 4 | `user_command` | Direct user/group command, not a claim that an account was created |

Arguments are `{kind: literal|symbolic, value}`. The conservative single-line
decoder never evaluates shell; complex substitutions, continuations and array or
positional expansions that can change argument count remain an opaque symbolic
tail. Simple same-line helper input assignments preserve literal
versions (for example `NODE_VERSION="22"`), while ambient/previous assignment
values stay unresolved. No `setup_deno` helper currently exists; Globnotes'
native Deno meaning belongs to its authored guidance, not a Docker inference.

### Authored frontmatter and review

`schema/deployment-authored.json` describes the optional object in `_lxc/*.md`.
Use the Globnotes frontmatter as the full exemplar. It separates evidence,
reviewed effects, listeners, first run, read-only service/relative HTTP GET
probes, named persistence roots, backup/cleanup boundaries and unknowns. There
are no executable commands, credentials, request bodies, arbitrary URLs or
redirect instructions in verification. Setup/auth choice and service stops for
consistent backup are operator actions requiring separate authorization.

Unknown fields, malformed variants, duplicate IDs, invalid evidence/hook/root/
listener/input references, context/phase conflicts, unnormalized paths, primary
port disagreements and cross-checkable service disagreements fail the build.
Literal filesystem paths may include spaces. HTTP paths must be normalized
listener-relative paths beginning `/`, without query, fragment or credentials;
percent escapes must be valid and decode to a normalized path without controls.
JSON predicates use JSON Pointers and typed scalar expectations.

Local evidence has repository path, inclusive line range and reviewed SHA256 of
the exact range bytes. The generator checks that the file/range exists and emits
its current SHA256 plus `current`/`needs_review`; authored status uses those
participating fingerprints, not unrelated HEAD changes. Missing reviewed local
hashes fail. Upstream references use `repository: <name>` and resolve a named
identity in `reviewed_against.upstreams` to commit-pinned public URLs:

```yaml
reviewed_against:
  installer_commit: ed0615fbb7eb7a3427c75602666be773c2de2a15
  upstreams:
    - name: core
      repo: https://github.com/jellyfin/jellyfin
      commit: 83d0d0e7f76e23e2e085c8ff67d28b772d35967d
      tag: v10.11.3
    - name: packaging
      repo: https://github.com/jellyfin/jellyfin-packaging
      commit: 12a5fb713de032ee311b5ec9c2639293aa329665
evidence:
  package-source:
    repository: packaging
    file: README.md
    start_line: 1
    end_line: 10
```

Each list entry requires `name`, HTTPS `repo` and exact 40-character lowercase
hex `commit`. `version` and `tag` are optional display metadata; a tag never
replaces the required resolved commit or selects the published URL. Names use
lowercase letters/digits, dots, underscores or hyphens, starting alphanumeric.
Unknown fields, duplicate names, unknown evidence names and missing/malformed
commits fail, including malformed unused identities. An explicitly supplied
upstream list must not be empty.

Existing `reviewed_against.application: {repo, commit, version}` and
`repository: application` remain supported without rewriting their output.
Legacy and named identities may coexist but share one namespace: a list entry
named `application` conflicts if the legacy identity is also present. Without
a legacy identity, `application` is an ordinary list name. Local evidence omits
`repository` and retains its file/range/SHA256 contract.

The published authored, deployment-section and script-summary JSON Schemas
derive from the same `DeploymentSchema` definitions during generation.
Their shape is validated offline; content agreement is a source-review task,
not live freshness validation. Drift preserves guidance with a warning rather
than presenting it as fresh verified behavior. Shared helper/framework citations
use the same source-anchor resolver as variable descriptors. Their separate
`reviewed_sources` maps retain full-file review fingerprints; source changes mark
framework guidance `needs_review` without turning unrelated line insertions into
broken citations. Full participating framework file hashes ensure changed inputs
change the artifact revision.

`selected_release.version`/`.commit` probe expectations must be supplied from an
independent installation identity, never copied from the response being checked.
The Globnotes example reviews v3.0.0 source; it does not pin future `latest`
installs. Fresh v3 deployments use port 80, `/var/lib/globnotes/notes` for notes
and `/var/lib/globnotes/state` for account and vault state. Complete the setup
screen before opening access to others. For offline account recovery, stop the
stock service and follow the `globnotes-offline` instructions in the catalogue
page. Existing v2 installations stay on 2.x until a migration tool ships.

### Mirrors and audit

Both generators omit mirrors with explicit `enabled: false`; missing/true means
enabled for compatibility. The agent generator validates enabled HTTPS bases
against the MCP URL contract and normalizes them before hashing and publishing.
Only URL fields are published by the agent manifest.
Codeberg is disabled because the configured mirror does not exist yet; setting
`enabled: true` re-enables the existing URL path after mirror creation.

`ruby tools/agent/tag-audit.rb` emits lexical review candidates when a canonical
tag or its registered aliases is absent from title/description. This is not
semantic validation or permission to auto-retag: review upstream purpose and
keep ambiguous/broad-category cases. The audit is read-only; LXC frontmatter
and installer `var_tags` defaults must agree under the shared catalogue policy.

After generating/building, independently validate the revision inventory, JSON
and manifest hashes:
`python3 tools/agent/validate-artifacts.py OUT` (requires python3-jsonschema).
Run its inventory regressions on the same generated output with
`python3 tools/agent/validate-artifacts_test.py OUT`.
Run it only inside the authorized execution container/guest, never on a host.

### Stable registry citations

`lxc-variables.yml`, `helpers.yml` and `framework-lxc.yml` use only source
anchors, never numeric source locations:

```yaml
evidence:
  - {file: misc/build.func, match: 'local final_cpu="${var_cpu:-1}"'}
```

`SourceEvidence` resolves each exact, case-sensitive substring against one
loaded source snapshot. Missing and ambiguous matches fail with the file and
anchor in the diagnostic; the resolver never chooses the first match silently.
When source genuinely repeats, add either a small exact `context` containing the
whole match or a positive one-based `occurrence`. Context filters the matches
first; occurrence, if also supplied, indexes that filtered set. Unknown fields,
missing files, invalid selectors and out-of-range occurrences also fail.

Published registry evidence remains `{file, line}` with current one-based line
numbers; source anchors/context are not shipped to consumers. At least one
resolved framework citation must actually read its documented `var_*` parameter
on that line. An allowlist, case label or another variable's read is insufficient.
The AST still supplies its own generated script-default citations; optional
application-authored deployment evidence retains its existing reviewed-range
contract. Anchors stabilize navigation, not semantics: keep source review hashes
separate and review changed code rather than weakening failed anchors.
