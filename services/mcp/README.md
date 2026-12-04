# proxmox-mcp

Read-only LXC discovery and install-command generation over `POST /mcp`.
The Worker uses the official MCP TypeScript server SDK 2.4.0 unmodified.
It returns JSON for both 2025 protocol revisions and current SDK clients;
no sessions, SSE, credentials, installer execution or Proxmox API access.

All project execution runs in dedicated agora CT 811,
`scripts-underground-mcp`, workspace `/root/scripts-underground/src`.
Source editing happens outside that container. See the project's Phase C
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
| 1 | `search_scripts` | Title-first matching across title, slug, tags and description; max 25 per page |
| 2 | `list_tags` | Prefix-filtered tags/counts; max 100 per page |
| 3 | `get_script` | Metadata, complete notes, links, execution context and variable names |
| 4 | `get_script_variables` | Unchanged Phase B descriptors; follow `next_cursor` for all variables |
| 5 | `build_install_command` | Validate string values and return an exact quoted command, never execute |
| 6 | `get_script_source` | Source chunks, max 8000 Unicode characters; follow `next_offset` |

Only `type: "lxc"` is accepted (optional on search/tags). Unknown input
properties are rejected. Every tool offers an optional `revision`; pin the
revision returned by discovery for coherent multi-call reads. Cursors pin
revision and filters. An unpublished revision returns `revision_unavailable`.

Every emitted tool result, including both structured JSON and the identical
JSON text, fits 24 KiB. Pages shrink to fit. Variables use optional
`limit`/`cursor` because full descriptors alone exceed that budget. No
descriptor fields are shortened. An indivisible oversized result returns
`result_too_large`, rather than silently cutting content.

Dynamic git suggestions are advisory, tokenless GitHub tag/branch lists
(up to 50 each), cached for 15 minutes. Failures return
`dynamic.status: "unavailable"`, never an invalid-value verdict.
The manifest is cached for five minutes; artifact bytes are SHA256-checked
against it. Details/sources use a bounded in-memory LRU, not Cache API.

Commands always include `mode='default'`, the selected mirror's `REPO_BASE`
and only non-default overrides. Assignments use POSIX single quotes.
Sensitive inputs such as `var_pw` must be configured locally on the Proxmox
host; never send a real secret to an agent. `null` effective values mean
unresolved expression/host-derived defaults, not empty strings. Domain
validation is syntactic, not proof of host/template availability or successful
installation. Commit > tag > branch precedence follows the descriptors;
nonempty `:-` defaults that shadow a requested selection cannot be cleared.

## Build and verify (inside CT 811 only)

After sourcing `/root/scripts-underground/env.sh`, in
`/root/scripts-underground/src/services/mcp`:

```sh
npm ci
npm run typecheck
npm test
npm run build
npm run check-dist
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
