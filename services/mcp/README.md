# proxmox-mcp

Read-only LXC discovery and install-command generation over `POST /mcp`.
The Worker uses the official MCP TypeScript server SDK 2.4.0 unmodified.
It returns JSON for both 2025 protocol revisions and current SDK clients;
no sessions, SSE, credentials, installer execution or Proxmox API access.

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
This server has no authentication, rate limiting or approval workflow.

## Tools

| # | Tool | Use |
|---|---|---|
| 1 | `search_scripts` | Case-insensitive words across title, slug, tags and description; all words AND canonicalized tags must match; max 25 per page |
| 2 | `list_tags` | Prefix-filtered tags/counts; max 100 per page |
| 3 | `get_script` | Metadata, complete notes, links, execution context and variable names |
| 4 | `get_script_variables` | Compact variables, defaults, domains and shared rules; `include_evidence: true` adds origin/citations; follow `next_cursor` |
| 5 | `build_install_command` | Validate string values and return an exact quoted command, never execute |
| 6 | `get_script_source` | Source chunks, max 8000 Unicode characters; follow `next_offset` |

Only `type: "lxc"` is accepted (optional on search/tags). Unknown input
properties are rejected. Every tool offers an optional `revision`; pin the
revision returned by discovery for coherent multi-call reads. Cursors pin
revision and filters. An unpublished revision returns `revision_unavailable`.

Every emitted tool result, including both structured JSON and the identical
JSON text, fits 24 KiB. Pages shrink to fit. Variables use optional
`limit`/`cursor` for larger sets, evidence and dynamic suggestions. No returned
field is shortened. An indivisible oversized result returns
`result_too_large`, rather than silently cutting content.

Dynamic git suggestions are advisory, tokenless GitHub tag/branch lists
(up to 50 each), cached for 15 minutes. Failures return
`dynamic.status: "unavailable"`, never an invalid-value verdict.
The manifest is cached for five minutes; artifact bytes are SHA256-checked
against it. Details/sources use a bounded in-memory LRU, not Cache API.
Only completed plain values are shared between requests. Cold overlapping
misses can fetch more than once; no request shares another's pending I/O.
Artifact configurations retain independent handlers/caches without closing
another configuration's active requests.

Search is owned by the dependency-free browser-compatible `src/search.ts`.
It splits CamelCase, acronyms and separators, preserves reviewed spellings
such as eBook/NoSQL, and normalizes ebooks/photos/libraries through reviewed
lexical aliases. Each word's best field contributes title 100, slug 70, tags
40, description 10; prefixes (3+ characters) contribute 60%. Exact contiguous
phrases add the best field bonus. Interior substrings never match. Ties use
normalized title then slug/id, without locale sorting. All distinct words AND
every tag must match; no automatic OR. Tag aliases come from generated
index.json (`tools/agent/tags.yml` owns the map). Unknown tags remain filters
and return guidance. Empty results can suggest distance-one corrections for
words of 5+ characters, only when the correction finds results with the same
filters; no correction is applied silently. Tokens/vocabulary are prepared
once per verified revision in memory. Cursors bind normalized words, canonical
tags, search version and revision.

Variable pages omit null help, false sensitivity and redundant empty behavior:
default operator `:-` restores the default on empty input; `-` permits empty.
Without an operator, `default.empty_semantics` states that behavior explicitly.
Variable `rules` IDs refer to the response-level `rules` array. Compatibility
facts appear once; evidence is opt-in. Dynamic tags/branches appear once in
`dynamic`, not duplicated in each variable domain.

Commands always include `mode='default'`, the selected mirror's `REPO_BASE`
and only non-default overrides. Assignments use POSIX single quotes.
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
For any accepted variable with `uses_default` empty semantics, explicit empty
input also produces an `empty_uses_default` warning with `variable`,
`default_value` and the full `default` descriptor. Unresolved expression/host
defaults have `default_value: null`; no shell expression is evaluated. Omitted
inputs and `empty_allowed` inputs do not produce that warning. Sensitive inputs
remain refused before default resolution. Warnings retain the string-or-object
array contract, with each structured warning shape declared in outputSchema.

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

Every command result includes `installer_tracking_ref: "main"` and
`installer_pinned: false`, including invalid results. Revision pins catalogue
and validation only. The command downloads the mirror's current main when run,
which may differ from inspected bytes; keeping REPO_BASE on main lets installed
containers receive framework/update changes. Source `source_url` instead names
exact revisioned bytes using public `manifest.site_url`, never the private fetch
origin; absent public URL means null.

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
on `127.0.0.1:8000`, set `ARTIFACTS_BASE_URL=http://127.0.0.1:8000` and
`ALLOWED_HOSTS=127.0.0.1,localhost` in `.dev.vars`, then start
`celld dev --no-watch --host 127.0.0.1 --port 9876` in this directory and run:

```sh
node test/integration.mjs http://127.0.0.1:9876/mcp
```

The integration uses the official SDK client plus raw legacy exchanges.
Command quoting is verified by replacing only the trailing installer
invocation with `env -0`; the installer and its curl invocation never run.
Stop the artifact server and celld by their recorded PIDs after each run.

`cold-burst.mjs` owns/stops its fixture and single-isolate celld. It uses only
test-process env controls (two-second handler budget), an external delayed
hashed manifest and gated index replies, then asserts 12 cold calls, 12 warm
calls and zero warm refetches. Pass an original bundle path and
`--expect-failure` to require the exact original HTTP 500 ownership failure.
Logs/results stay in an owned directory under disk-backed TMPDIR.
