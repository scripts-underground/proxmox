# proxmox-mcp

Read-only LXC discovery and install-command generation over `POST /mcp`.
The Worker uses the official MCP TypeScript server SDK 2.4.0 unmodified.
It returns JSON for both 2025 protocol revisions and current SDK clients;
no sessions, SSE, credentials, installer execution or Proxmox API access.

Use the [public Cloudflare Workers endpoint](https://proxmox-mcp.scripts-underground.workers.dev/mcp)
for the read-only LXC catalogue without authentication or server setup. You can
also [self-host on Proxmox](../../_pve/proxmox-mcp.md) or deploy your own Worker.

All project execution runs in dedicated agora CT 811,
`scripts-underground-mcp`, workspace `/root/scripts-underground/src`.
Source editing happens outside that container. See the project's MCP
plan and execution helpers for the delivery/access route.

## Configuration

| # | Worker variable | Default / meaning |
|---|---|---|
| 1 | `ARTIFACTS_BASE_URL` | `https://scripts-underground.org`; site root serving `/agent/v1/` |
| 2 | `ALLOWED_ORIGINS` | Empty; any present Origin is refused unless exactly listed, comma-separated |
| 3 | `ALLOWED_HOSTS` | Empty disables Host checks; comma-separated hostnames/IPs, ports ignored |

Host checks apply to every route, canonicalizing case, trailing dots and IP
forms. Origin checks prevent ordinary cross-origin requests, not DNS
rebinding. An explicit Host allowlist supplies the latter protection.
Listed browser origins can preflight `/mcp` and make JSON POST requests;
GET/DELETE are not supported on that endpoint.
This server has no authentication, rate limiting or approval workflow.

## Tools

| # | Tool | Use |
|---|---|---|
| 1 | `search_scripts` | All words AND canonicalized tags; default 10, max 25; items contain `slug`, `title`, `tags`, `snippet` and `matched` |
| 2 | `list_tags` | `tags` maps canonical tags to counts; case-insensitive prefix; default 30, max 100 |
| 3 | `get_script` | Metadata/notes, true flags, script and framework variable names and compact deployment summary; `section` pages guidance, `field` recovers prose |
| 4 | `get_script_variables` | Pass `names` from `get_script` for targeted descriptors; defaults to script-declared descriptors and other framework names; `include_evidence` adds source audit data |
| 5 | `build_install_command` | Validate every accepted input and return a quoted command with installer tracking and pin status; `include_details: true` adds an audit of effective values, Git selections, notices and execution context |
| 6 | `get_script_source` | Source chunks, max 8000 Unicode characters; follow `next_offset` |
| 7 | `plan_deployment` | Shared command validation and installer tracking and pin status, supplied override descriptors and unchecked host facts with full requirements; `include_details: true` adds an audit of all descriptors and sources, notices and script metadata |

Only `type: "lxc"` is accepted (optional on search/tags). Unknown input
properties are rejected. Every tool offers an optional `revision`; pin the
revision returned by discovery for coherent multi-call reads. Cursors pin
revision and filters. An unpublished revision returns `revision_unavailable`.

Every emitted tool result, including both structured JSON and the identical
JSON text, fits 24 KiB. Pages shrink to fit. If one entry still exceeds the
budget, display prose (title, description, notes, variable label/help) may be
shortened with ` [truncated]` and a `truncated` entry naming the field and
`follow_up: {tool, args}`. A shortened search snippet ends in ` [truncated]`
and is at most 160 Unicode characters. Pass the hit's `slug` and the page's
`revision` to `get_script` for the full description. An oversized search title
can still have a page-level `truncated` entry. Search matches and ranks on the
entire description.

Follow recovery handles before relying on abbreviated prose, especially notes.
`get_script` with `field` (a prose JSON pointer), `offset` (default 0) and
`length` (default/max 8000) returns `text`, `total_chars`, `next_offset` and
`revision`. Offsets count Unicode code points, as in `get_script_source`.
Follow `next_offset` to null to recover the exact text, including Unicode and
newlines. Allowed pointers are `/title`, `/description`, `/notes_markdown`
and `/variables/<index>/label` or `/variables/<index>/help`. No defaults or
secrets are exposed through this route. Identities, commands, source, hashes,
defaults, domains, rules and compatibility facts are never shortened. An
irreducible oversized result returns `result_too_large`.

Dynamic git suggestions are advisory, tokenless GitHub tag/branch lists
(up to 50 each), cached for 15 minutes. Failures return
`dynamic.status: "unavailable"`, never an invalid-value verdict.
The manifest is cached for five minutes; artifact bytes are SHA256-checked
against it. Details/sources use a bounded in-memory LRU, not Cache API.
Manifest and artifact downloads have a five-second deadline and a 4 MiB
body cap. Mirror discovery uses a shorter one-second deadline.
Only completed plain values are shared between requests. Cold overlapping
misses can fetch more than once; no request shares another's pending I/O.
Artifact configurations retain independent handlers/caches without closing
another configuration's active requests.

Search is owned by the dependency-free browser-compatible `src/search.ts`.
Queries are case-insensitive and split on separators, never capitalization.
Indexed text also splits CamelCase and acronyms, keeping whole spellings as
exact alternatives. Reviewed spellings such as eBook/NoSQL stay intact, and
lexical aliases normalize ebooks/photos/libraries. Each word's best field
contributes title 100, slug 70, tags 40, description 10; prefixes (3+ characters)
contribute 60%. Exact contiguous
phrases add the best field bonus. Interior substrings never match. Ties use
normalized title then slug/id, without locale sorting. All distinct words AND
every tag must match; no automatic OR. Tag aliases come from generated
index.json (`_data/tags.yml` owns the map). Unknown tags remain filters
and return guidance. Empty results can suggest distance-one corrections for
words of 5+ characters. At most 32 candidates are checked in query-word order,
then vocabulary order. Only corrections that find results with the same filters
are suggested; no correction is applied silently. Tokens/vocabulary are prepared
once per verified revision in memory. Cursors bind normalized words, canonical
tags, search version and revision.
`matched: ["title", "slug", "tags", "description"]` contains only fields
with accepted text-token matches, in that order; it is not a confidence score.
Empty text queries return `matched: []`, even with tag filters. Ranking and
provenance use the same matching pass; full matched paragraphs are not repeated.

`get_script` reports `script_variable_names`, `framework_variable_names` and
only true `flags` (omitted if none). It includes compatibility without source
evidence. Use names from either array to read the descriptors for each override
before building a command. Variable reads
default to `scope: "script"`: only descriptors whose origin is script-declared
(including sizing/OS defaults) are returned in `items`. Other accepted names
appear in `framework_names`, with `framework_total`. `scope: "framework"`
returns only inherited descriptors; `scope: "all"` restores the previous full
view. `names: ["var_brg", "var_cpu"]` selects exactly those descriptors in
request order, regardless of scope; duplicate names are collapsed, an empty
list selects none, and any unknown name rejects the entire read without
echoing inputs. The command builder always accepts/validates the full set.

`limit`/`cursor` page descriptors followed by framework names in one stream;
`total` counts selected descriptors, not framework names. Continue until
`next_cursor` is null even if a page has no descriptors. Cursors bind slug,
revision, scope, names, evidence and dynamic selectors; keep them unchanged.
Variable pages omit null help, false sensitivity and redundant empty behavior:
shell operator `:-` uses the default for empty or unset values; `-` uses it
only for unset values. Without an operator, `default.empty_semantics` states
the empty behavior explicitly. An empty value that does not trigger the default
still has to pass the [variable domain](../../tools/agent/README.md#variable-contract).
Variable `rules` IDs refer only to rules used on that page; unrelated rules
are omitted. `include_evidence: true` adds compatibility, descriptor sources
and `domain.bounds_scope` when present. Dynamic tags/branches appear once in
`dynamic`, not duplicated in each variable domain.

Commands always include `mode='default'`, the selected mirror's `REPO_BASE`
and POSIX-quoted assignments for every accepted input the caller supplied,
even when it matches the script default. Unrequested inputs stay omitted, so
values already exported in the Proxmox shell can still take precedence for
those inputs.
Sensitive inputs such as `var_pw` must be configured locally on the Proxmox
host; never send a real secret to an agent. `null` effective values mean
unresolved expression/host-derived defaults, not empty strings. Domain
validation is syntactic, not proof of host/template availability or successful
installation. Commit > tag > branch precedence follows the descriptors;
nonempty omitted defaults return `shadowed_by_default`; explicit empty `:-`
overrides return `cannot_clear_default`. Both report requested/effective
selection, blocking variable, default and operator. Explicit higher-priority
inputs produce structured `selection_shadowed` warnings for lower requested
modes (a branch can still affect initial cloning).
An explicit empty value is passed as `name=''`, overriding any inherited value.
For any accepted variable with `uses_default` empty semantics, explicit empty
input lets the script apply its default and produces an `empty_uses_default`
warning with `variable`, `default_value` and the full `default` descriptor.
Unresolved expression/host defaults have `default_value: null`; no shell
expression is evaluated. Omitted
inputs and `empty_allowed` inputs do not produce that warning. Sensitive inputs
remain refused before default resolution. Warnings retain the string-or-object
array contract, with a common extensible warning object in outputSchema.

`invalid_value` includes `reason`, `expected` domain and a format example.
Integer bounds retain units/scope: framework config-file policy is CPU 1-128,
RAM >=256 MiB, disk >=1 GiB. RAM's decimal-string maximum comes from signed
64-bit resource comparisons; disk <=8796093022207 GiB comes from signed
GiB-to-KiB arithmetic. These are representation limits, not capacity promises.
Oversized decimal inputs are compared with BigInt.

Compatibility is separate from template vocabulary. AST-declared default
OS/version and direct install-hook package commands are facts, not support
lists. Conflicting package-manager families or cited source guards return
`incompatible_os`; other nondefault targets warn "not verified for this script".
A default target still is not an independently tested installation.

Command results default to `valid`, `command`, `errors`, concise `warnings`,
`installer_tracking_ref: "main"`, `installer_pinned: false` and `revision`,
including on validation failures. `include_details: true` additionally returns
`effective_values`, `requested_selection`, `effective_selection`,
`execution_context` and `notices`. Shadowing, empty-default and compatibility diagnostics
remain in the compact result. Errors direct callers to the appropriate
`get_script_variables` names/scope, without relaxing validation.

Revision pins catalogue and validation only. Both command and plan results
report that the installer tracks the mirror's current `main` without pinning,
so the command can download different bytes than those inspected. Installed updater code/libraries are
frozen in bundles; later base-relative fetches use the baked main REPO_BASE.
Detailed results put this moving-main notice, the syntax-only validation
notice and any unresolved host/expression-default notice in `notices`.
Source `source_url` instead names
exact revisioned bytes using public `manifest.site_url`, never the private fetch
origin; absent public URL means null.

### Deployment planning and guidance

Both command tools accept only mirror names in the manifest. Disabled mirrors
are absent from the enum and refused, without fallback. Registration reads the
cached manifest to advertise that enum; it does not fetch script/index data.

`plan_deployment` takes the same identity, mirror, values and revision as
`build_install_command`. One `prepareCommand` owns validation, compatibility,
Git precedence, quoting and emission for both tools. `valid` means static input
validation, never approval to execute or proof of target-host readiness.

Default plans add requested and effective value rows, emitted flags and
descriptors/rules for supplied non-sensitive inputs, unresolved inputs and
unchecked host facts to the compact command result. Git selections appear
when present. Requested `""` stays distinct
from omission. Effective values are static inputs, not observed CT settings;
expression/host-derived values remain null. Empty auto-selected storage/ID
inputs are explicitly unresolved. Unknown and sensitive inputs are refused;
rejected secret values never enter the audit or descriptor output.

`unresolved` groups names by default kind. Every plan has
`host_facts: {status: "unchecked", items: [...]}` for the selected Linux/OVS bridge,
active rootdir and vztmpl storage roles, free CTID/configs/backing volumes,
OS/version/host-architecture template availability, free CPU/RAM/disk plus
template staging space, and the selected onboot effect. Each fact has an `id`,
`target` and full `requirement` by default, including script-specific
architecture/libc requirements when present.
The MCP never queries the host or runs these checks.

Host-check targets expose the relevant effective defaults without repeating them
as value rows. The default contains the planning checklist. For an audit,
`include_details: true` adds `summary`,
`script_variable_names`, `compatibility`, `deployment` and `values_semantics`.
It also adds the detailed command fields and all non-sensitive descriptors
with evidence. Descriptor lists shrink to fit the
wire budget with `variables.total` and an exact-name `variables.follow_up`
handle to `get_script_variables`; rules are page-local. Follow it to completion.
Commands/defaults/domains/constraints are never shortened. Irreducibly oversized
plans return `result_too_large`, not a partial command or input audit.

Normal `get_script` results carry the artifact's compact `deployment`:
authored review status/runtime highlights/warnings, partial observed counts,
framework reference and section names/counts (read with the `section` selector).
Review identities and artifact paths stay in detailed reads. Missing guidance is
`authored.status: "not_authored"`, not evidence of no effects, services or data.
No effect inference or live upstream fetch is performed by handlers.

Read full guidance with `get_script {type:"lxc", slug, section}` where section is
`effects`, `verification`, `persistence` or `framework`. `limit` defaults to 100;
actual pages shrink under the 24 KiB dual-channel budget. `items`, exact `total`
and `next_cursor` preserve stored order losslessly. Cursors bind revision, slug,
section and `include_evidence` (default false); keep selectors unchanged.
Section paging and prose `field`/`offset`/`length` are mutually exclusive;
`cursor`, `limit` and `include_evidence` require a section.

Section `context` accompanies every page, retaining coverage/opacity, conditions,
first-run state, backup consistency, cleanup/preservation boundaries and unknowns
as applicable. `include_evidence: true` retains inline source references and
returns only authored reference IDs used by page items/context. Framework pages
contain shared effects followed by named `kind: "helper"` records; sequence,
review status, source hashes and onboot semantics stay in context. All files use
the same revision and hash-checked `Artifacts` read path. Absent authored sections
return an empty page plus authored status, not a claim of empty deployment state.
Reviewed GET/service probes are declarative guidance only, never executed.

## Build and verify (inside CT 811 only)

After sourcing `/root/scripts-underground/env.sh`, in
`/root/scripts-underground/src/services/mcp`:

```sh
npm ci
npm run typecheck
npm test
npm run build
npm run check-dist
node test/cold-burst.mjs dist/worker.js
node --import tsx test/search-corpus.mjs ../../_site
```

`dist/worker.js` is a single ESM bundle; `dist/wrangler.json` has
`no_bundle: true` for hosts without Node/esbuild. The source Wrangler config
also runs the prebuilt bundle. For live integration, serve the built `_site`
on an unused port such as `127.0.0.1:8011`, set `ARTIFACTS_BASE_URL=http://127.0.0.1:8011` and
`ALLOWED_HOSTS=127.0.0.1,localhost` in `.dev.vars`, then start
`celld dev --no-watch --host 127.0.0.1 --port 9887` in this directory and run:

```sh
ARTIFACTS_BASE_URL=http://127.0.0.1:8011 node test/integration.mjs http://127.0.0.1:9887/mcp
```

Do not reuse ports 8000/9876 or the frozen `/root/scripts-underground/demo`:
they belong to the user's demo. Use a fresh site build and separate runtime
directory/config for verification.

The integration uses the official SDK client plus raw legacy exchanges. It
explicitly validates every structured result against the advertised output
schema (including handler errors, which SDK clients otherwise skip), checks scopes,
defaults, planning parity, section reconstruction and recovery, and prints logical payload sizes for context
samples. `test/context-sizes.mjs <mcp-url>` captures the same sizes separately,
using the target worker's advertised mirror with no separate artifact URL;
`--baseline` measures the old full-variable default for both variable samples.
Sizes are UTF-8 JSON bytes, not token counts; result envelopes include both
channels, whereas logical payload sizes count one copy. `tools/list` is measured
as the SDK client's full returned catalog object.
Command quoting is verified by replacing only the trailing installer
invocation with `env -0`; the installer and its curl invocation never run.
Stop the artifact server and celld by their recorded PIDs after each run.

`cold-burst.mjs` owns/stops its fixture and single-isolate celld. It uses only
test-process env controls (two-second handler budget), an external delayed
hashed manifest and gated index replies. After SDK schema discovery, it restarts
its own stateless worker so BOTH manifest and index caches are cold. It asserts
12 concurrent cold calls with independently owned manifest misses, 12 warm
calls and zero warm refetches. Pass an original bundle path and
`--expect-failure` to require the exact original HTTP 500 ownership failure.
Logs/results stay in an owned directory under disk-backed TMPDIR.
