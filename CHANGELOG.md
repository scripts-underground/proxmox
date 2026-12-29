# Changelog

## 2026-12-29

Everything since 2026-07-16. The catalogue now has 607 containers, 29 addons, 12 Proxmox VE tools and 11 VM installers.

### Breaking

- IronClaw installs 1.x, which cannot read the data of 0.x. The current updater leaves 0.x as it is; to move, install a new container (#194, #196).
- Calibre-Web Automated stays on 4.x. Version 5.0 is a new application and is not supported yet (#196).
- Globnotes installs v3. Existing v2 containers stay on v2 (#140).
- Uptime Kuma, Excalidash, Ollama, BookLore and Autocaliweb are served on port 80 (#15, #20, #28, #50). Updating BookLore moves an existing installation there too.

### Feature

- Most of the catalogue was ported from community-scripts, including 23 addons (#40). Among the scripts written here are Calibre-Web Automated, Communico, Globnotes, HedgeDoc, Kanboard, Kosmozoo, LocalSend-NAS, Netdata, Open WebUI, Pingvin Share, REA, Scrutiny and Strata.
- In most apps, `update --clean` installs the selected release again, also when nothing is newer, and an update that stopped halfway is done again the next time (#48).
- Containers can start with the host, and the installer checks the chosen network bridge (#142).
- Many apps can be installed from a fork, a branch, a tag or a commit, also from the website (#18, #189).
- A read-only MCP server lets AI assistants search the catalogue and plan an installation (#136). It can be installed on the Proxmox VE host or in a container (#175).

### Fix

- Updates of HedgeDoc, Pingvin Share, HomeBox, Hoodik, Cleanuparr, Gotify, Gogs, Kavita, Storyteller, Kanboard and Shiori could lose user data, and no longer do (#189, #194).
- Every update of Mafl misplaced its settings. The updater now leaves them in place, and puts misplaced ones back when it installs a release (#196).
- Restoring a backup never deletes mounted data (#189).
- Failed downloads, release checks and installers end as failures, not as success (#189).
- All VM installers create a VM that starts, and the printed password works. OPNsense, Nextcloud, ownCloud and TurnKey start their official installer, which you finish in the console (#189).
- The hardware acceleration tool no longer opens every device to a container when it passes USB through (#189).
- Whisparr, Recyclarr, Configarr, Ombi, Shiori, IronClaw, InvenTree and RomM can be installed again (#189, #194).
- Apps that download a release can be installed on Alpine again (#196).

### Known limits

- An existing container keeps the `update` command it was installed with, without the fixes above. To update with them, run the command from the website inside the container instead of `update`. If the app was installed from a fork, a branch or a commit, choose the same one on the website first.
- A new privileged container gets access to all devices for USB passthrough. Unprivileged ones, the default, do not.
- About 20 apps may not install or update with the newest version of their project, because it changed its files or its Node.js version.
- Zammad cannot be installed on Debian 13, which rejects the key of its package source. Use the default, Debian 12.
- Existing Redis and Anytype containers trust Redis's revoked signing key until they are updated.
- Installing OPNsense, Nextcloud, ownCloud or a TurnKey appliance to its disk is not tested; only the start of the installer is.

## 2026-07-16

### Fix

The top-level `LICENSE` gained the upstream `Copyright (c) 2021-2025 tteck | community-scripts ORG` line to preserve MIT §3 attribution. The four framework files (`misc/build.func`, `misc/install.func`, `misc/core.func`, `misc/error_handler.func`) whose copyright headers were rewritten in commit `33ccf9d` had the upstream `community-scripts ORG` line restored alongside the fork's copyright.

- Restore upstream MIT copyright attribution in LICENSE and framework file headers [<HEAD>]

## 2026-06-28

### Breaking

The framework was converted from the upstream Proxmox VED layout to the fork's own infrastructure. All telemetry was removed (`misc/api.func` deleted — 1475 lines), `description()` was renamed to `complete_install()` and expanded to own the `post_install_script` hook, the bootstrap shim was slimmed to 14 lines, and dead variables (`METHOD=`, `RANDOM_UUID`/`EXECUTION_ID` exports) were stripped. The Diagnostics menu option was removed alongside all `post_*_to_api` calls. Framework files now pass `bash -n`.

- Fork-shape framework files: remove telemetry, rename description to complete_install, slim bootstrap shim [483964d]

### Feature

Every script in the project was ported from the upstream JSON-pair metadata format to the fork's single-file format with YAML frontmatter. The script catalog covers LXC, Addon, PVE, and VM types — 107 files across `scripts/` and their corresponding `_<type>/` page stubs. Host-bound addon scripts that should not have user-facing script pages were removed from the catalog (add-iptag, add-tailscale-lxc, code-server, netdata).

- Port scripts and content pages to fork format [64f4e53]

Syntax highlighting was replaced with a custom AST-driven rendering pipeline. The Go-based tool (`tools/ast/main.go`) uses mvdan/sh to parse bash scripts into typed token spans (16 token kinds) and emits schema-v2 JSON under `_ast/`. The Jekyll layout renders source code using these tokens directly, eliminating highlight.js (1253 lines of vendored JS and CSS removed). The tool also classifies scripts for safety (host-bound logic, external sources, eval, tool flags) — data consumed by the Jekyll plugin for per-page safety warnings.

- Replace highlight.js with AST-driven token rendering [6af051c]

A complete documentation suite was added: architecture (`docs/architecture.md`), script-AST reference (`docs/script-ast.md`), contributor guide (`docs/contributor-guide.md`), function reference (`docs/function-reference.md`), and migration guide (`docs/migration.md`). `AGENTS.md` was updated with contributor conventions, and `TODO.md` was added to track pre-release framework tasks.

- Add fork documentation suite [d80ba16]

### Chore

Development tooling was added to enforce shell script quality via pre-commit hooks (shellcheck, shfmt, trailing-whitespace, end-of-file-fixer, check-yaml, check-added-large-files).

- Add pre-commit hooks for shell script quality [<HEAD>]

### Fix

A parse-breaking orphan curl tail in `error_handler.func` (leftover from `_send_abort_telemetry` deletion) was removed. A live call to the deleted `post_to_api` function in `build.func`'s `create_lxc_container` was also removed. All six `.func` files now pass `bash -n` cleanly.

- Fork-shape framework files: remove telemetry, rename description to complete_install, slim bootstrap shim [483964d]
