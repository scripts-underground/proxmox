---
slug: globnotes
title: Globnotes
tags: [notes, markdown]
logo: /assets/logos/globnotes.webp
by: alexindigo
repo: https://github.com/alexindigo/globnotes
site: https://github.com/alexindigo/globnotes
port: 80
cpu: 2
ram: 2048
disk: 8
maintainer: alexindigo
deployment:
  schema_version: 1
  reviewed_against:
    installer_commit: ce946992571e5f292146d18d4da3bcf047eee8f4
    application:
      repo: https://github.com/alexindigo/globnotes
      commit: 214f6e145787973cebfcd9d7888b5f54329fd256
      version: 3.1.1
  notes_ref: /lxc/globnotes/
  evidence:
    gn-download: {file: scripts/lxc/globnotes.sh, start_line: 588, end_line: 618, sha256: 85b5cf42a4178646f0958f179a232c295abe233e2685dec4f249688a403031d2}
    gn-build: {file: scripts/lxc/globnotes.sh, start_line: 620, end_line: 648, sha256: d04166c06972a32cb5067e6f92dc28c90f476d39d0d5a7d432302dd93b5077ca}
    gn-paths:
      - {file: scripts/lxc/globnotes.sh, start_line: 56, end_line: 131, sha256: 11abd3bbb26203f5ebb0442871427849f55a4365b9793d093becb7729f0d8718}
      - {file: scripts/lxc/globnotes.sh, start_line: 758, end_line: 773, sha256: b5d87f14f3b92dc6ae0416482f6f6d6153cea03eb5d0ea8e921bdec2b3673c9f}
    gn-install: {file: scripts/lxc/globnotes.sh, start_line: 749, end_line: 806, sha256: 2c765f2b64e7848e6635f4740abfc3b80fb0f90555beaa370aa93fc9d8e2c159}
    gn-env-unit:
      - {file: scripts/lxc/globnotes.sh, start_line: 85, end_line: 95, sha256: 54faf4efe58d74e229e22b563fe2eea33702d1915500034479a648caf7d40dfb}
      - {file: scripts/lxc/globnotes.sh, start_line: 303, end_line: 329, sha256: 82b20f715fe5116ec309e0b45c168ea1e0b4f39c32f63ffb2cdbe0dcf5234033}
      - {file: scripts/lxc/globnotes.sh, start_line: 783, end_line: 789, sha256: 837422e89a7271e665d401237bf0c368ac2addfc2ba776b162d5dfb79364c7b7}
    gn-health: {file: scripts/lxc/globnotes.sh, start_line: 659, end_line: 674, sha256: 05fb30145d6074080801dda2608f7b9e2cdf7a253609f98205299d231e9762a2}
    gn-v3-listener:
      - {file: scripts/lxc/globnotes.sh, start_line: 133, end_line: 168, sha256: cf582f96c3d1dcc1108845a9b34d45344a97139bf04154867d7233d58d625b22}
      - {file: scripts/lxc/globnotes.sh, start_line: 180, end_line: 222, sha256: 068ae3347a8b80c18e6967579caaf007afdeb684bff783ff319fed4a419e3a40}
      - {file: scripts/lxc/globnotes.sh, start_line: 276, end_line: 296, sha256: 4effc7ad8241f42c0197b77ca36d55cec54abf8dd583f54479bd81823f3416f8}
      - {repository: application, file: server/config/cli.ts, start_line: 41, end_line: 62}
      - {repository: application, file: server/config/cli.ts, start_line: 90, end_line: 108}
    gn-marker:
      - {file: scripts/lxc/globnotes.sh, start_line: 47, end_line: 54, sha256: bad5efcc22e965098d1e0f5d2d6a05be54757bc064c29e293523cc27d42c3447}
      - {file: scripts/lxc/globnotes.sh, start_line: 792, end_line: 796, sha256: 7516acf81c1290e8a18b2413ac7a1dc97975bc535580cfe9fd2be2151dae2c26}
      - {file: scripts/lxc/globnotes.sh, start_line: 1009, end_line: 1018, sha256: 62773c593ee3435dce8e8b109c1203e63d72fe97992d98aaf0537904395e34ef}
    gn-offline:
      - {file: scripts/lxc/globnotes.sh, start_line: 331, end_line: 440, sha256: 956aa9468f78a04bf707b3582c502e514f421d824b9c1e3cb7a48dd4836d459f}
    gn-update:
      - {file: scripts/lxc/globnotes.sh, start_line: 676, end_line: 685, sha256: e7f32d18ee725a617c15355addae52ad6a44b63e143a414d7dbaec6601e018e9}
      - {file: scripts/lxc/globnotes.sh, start_line: 457, end_line: 489, sha256: a54ed36f0ce6aea61cb1ce9819e72dbedcb501e00747e7f1d0fe7cc136220ca7}
      - {file: scripts/lxc/globnotes.sh, start_line: 903, end_line: 1045, sha256: fcde3ac7e82320b87a48ea650e02f3b4a7c72c30667b9083bed570a0e39ed598}
    gn-notes: {file: _lxc/globnotes.md, start_line: 230, end_line: 400, sha256: c0051a87c0bde3aa8a5bbe25addf596ac0ac9bb0514e6de0d47854a800a9c6f6}
    gn3-dockerfile: {repository: application, file: Dockerfile, start_line: 7, end_line: 27}
    gn3-config: {repository: application, file: docs/configuration.md, start_line: 5, end_line: 67}
    gn3-endpoint: {repository: application, file: server/api/endpoints/_/api/config/get.ts, start_line: 7, end_line: 20}
    gn3-projection:
      - {repository: application, file: server/vaults/routes.ts, start_line: 265, end_line: 281}
      - {repository: application, file: server/auth/projection.ts, start_line: 12, end_line: 24}
    gn3-bootstrap: {repository: application, file: server/api/endpoints/_/api/setup/get.ts, start_line: 1, end_line: 8}
    gn3-first-run: {repository: application, file: docs/accounts-and-access.md, start_line: 7, end_line: 20}
    gn3-state:
      - {repository: application, file: docs/configuration.md, start_line: 57, end_line: 67}
      - {repository: application, file: docs/accounts-and-access.md, start_line: 135, end_line: 137}
      - {repository: application, file: docs/plugin-api.md, start_line: 10, end_line: 20}
  effects:
    - id: native-deno
      kind: runtime
      context: guest
      phase: install
      hook: install_script
      condition: selected_release_validates
      summary: Native Deno; exact version comes from matching build/runtime pins in the selected release Dockerfile, not Docker installation.
      runtime: {name: deno, version_policy: release_source_pin, reviewed_version: 2.9.6, used_for: [build, runtime]}
      evidence: [gn-download, gn3-dockerfile]
    - id: frozen-client-build
      kind: build
      context: guest
      phase: install
      hook: install_script
      condition: download_succeeded
      summary: Build as globnotes with frozen dependencies, build:client and server dependency cache; verify released lock is unchanged.
      evidence: [gn-build]
    - id: install-system-resources
      kind: install
      context: guest
      phase: install
      hook: install_script
      condition: validated_paths
      summary: Install ca-certificates/curl/jq/unzip, create missing globnotes account/directories, publish code and systemd unit, enable/start and check release identity.
      evidence: [gn-install]
    - id: transactional-update
      kind: update
      context: guest
      phase: update
      hook: update_script
      condition: selected_same_major_release_due_including_forced_redeploy
      summary: >-
        Unforced same-version checks do not stop the service or rebuild. For a due deployment, validate the download, stop the service, copy the cache independently, and publish the rebuilt code and cache. Check version and revision before publishing the marker. Failures during replacement, verification or marker publication trigger an attempt to restore the prior code, cache, marker and running state, not persistent data. The fixed updater attempts the same recovery on offline helper publication failure. Older updaters can fail to publish the helper after the new release and marker are in place, without rolling back. Inspect updater output for retained recovery paths.
      evidence: [gn-update, gn-notes]
    - id: offline-recovery-helper
      kind: install
      context: guest
      phase: install
      hook: install_script
      condition: v3_install_succeeds
      summary: Installs globnotes-offline. For recovery as root inside the CT, stop the stock globnotes.service, follow the account recovery notes, and restart after checking the result.
      evidence: [gn-offline, gn-notes]
  listeners:
    - id: http
      protocol: http
      primary: true
      bind_default: 0.0.0.0
      port_default: 80
      configuration: {file: /etc/globnotes/env, host_key: GLOBNOTES__SERVER_HOST, port_key: GLOBNOTES__SERVER_PORT, prefix_key: GLOBNOTES__SERVER_PATHPREFIX}
      condition: service_running
      evidence: [gn-env-unit]
  first_run:
    condition: fresh_v3_state_without_preseeded_account
    setup_required: true
    default_password: not_provisioned
    action: On port 80, restrict access and complete Set up globnotes first. With the default single vault, choose a login, password and Everybody else access; the first account becomes that vault's Admin. No default password is installed.
    evidence: [gn-notes, gn3-config, gn3-first-run]
  verification:
    - id: service
      kind: service_status
      context: guest
      intent: read_only
      manager: systemd
      unit: globnotes.service
      expected: {active: active, enabled: enabled}
      condition: completed_install_or_normally_running_deployment
      evidence: [gn-env-unit]
    - id: release-identity
      kind: http_get
      method: GET
      context: guest
      intent: read_only
      listener: http
      path: /_/api/config
      condition: Use the effective v3 bind address, port, path prefix and allowed Host value.
      authentication: not_required
      expected_status: 200
      json:
        - {pointer: /version, op: equals_expected, expected_from: selected_release.version}
        - {pointer: /revision, op: equals_expected, expected_from: selected_release.commit}
        - {pointer: /setupRequired, op: type, value: boolean}
      evidence: [gn-health, gn-v3-listener, gn3-config, gn3-endpoint, gn3-projection]
    - id: fresh-setup
      kind: http_get
      method: GET
      context: guest
      intent: read_only
      listener: http
      path: /_/api/setup
      condition: For fresh v3 state without a preseeded account, use the same effective bind address, port, path prefix and allowed Host value as release-identity.
      authentication: not_required
      expected_status: 200
      json:
        - {pointer: /setupRequired, op: equals, value: true}
      evidence: [gn-v3-listener, gn3-config, gn3-bootstrap, gn3-first-run]
  persistence:
    - id: notes
      path: {default: /var/lib/globnotes/notes, override_env: GLOBNOTES_GLOBNOTES_PATH}
      role: essential
      sensitive: true
      backup: required
      contents: >-
        Back up notes, attachments, hidden files and vault-side plugin backup material
        from every vault, not just /var/lib/globnotes/notes. Include paths declared
        through vaults.entries.<name>.path (GLOBNOTES_<NAME>_PATH) and vault directories
        created or adopted through the app under the configured vaults.basepath
        (GLOBNOTES__VAULTS_BASEPATH).
      evidence: [gn-env-unit, gn-notes, gn3-state]
    - id: app-state
      path: {default: /var/lib/globnotes/state, override_env: GLOBNOTES__METADATA_PATH, install_input: var_lxc_globnotes_metadata_path}
      role: essential
      sensitive: true
      backup: required
      contents: Entire state directory. _/ holds accounts, the sign-in signing key and instance vault records; each vault subdirectory holds access, settings, search index, branding and plugin data.
      evidence: [gn-paths, gn-notes, gn3-config, gn3-state]
    - id: operator-config
      path: {default: /etc/globnotes}
      role: essential
      sensitive: true
      backup: required
      contents: Operator configuration including the systemd EnvironmentFile /etc/globnotes/env. Keep copies private.
      evidence: [gn-env-unit, gn-notes]
    - id: deno-cache
      path: {default: /var/cache/globnotes, override_env: DENO_DIR}
      role: rebuildable_with_caveat
      backup: operator_choice
      contents: Dependency cache includes cached plugin imports; updater preserves it. Deletion can break cached-only startup/plugin imports until repopulated.
      evidence: [gn-env-unit, gn-update, gn-notes]
    - id: code-runtime
      path: {default: /opt/globnotes}
      role: release_artifacts
      backup: operator_choice
      contents: Source, runtime, release identity and generation-owned mutable dependency lock; retain matching generation for exact recovery.
      evidence: [gn-build, gn-env-unit, gn-notes]
    - id: installer-marker
      path: {default: /root/.globnotes}
      role: installer_bookkeeping
      backup: deployment_recovery
      contents: HOME-based installed-version marker under normal root invocation; not the application state directory.
      evidence: [gn-marker]
    - id: scratch
      path: {default: /var/lib/globnotes/tmp, override_env: TMPDIR}
      role: temporary
      backup: not_required
      contents: Runtime scratch, separate from notes/state; not permission to delete while running.
      evidence: [gn-env-unit]
  backup:
    include: [notes, app-state, operator-config]
    consistency: Stop service under separate authorization, or use an appropriate consistent filesystem/database snapshot; copying only index.sqlite while writers run is not complete.
    additional: Include configured external plugin backup destinations and vault-side history/ledger files; state relocation does not relocate those files.
    evidence: [gn-notes, gn3-state]
  cleanup:
    automatic: false
    preserve: [notes, app-state, operator-config]
    guidance: Updater removes only its own staging/retired trees after successful processing. Inspect retained recovery paths; never generalize this into a directory sweep or app-data deletion command.
    evidence: [gn-update, gn-notes]
  unknowns:
    - Guest template services and other listeners are not exhaustively known.
    - Effective roots, network settings and plugin destinations need local inspection.
    - Resolve both HTTP probes from the active v3 configuration. Environment overrides win over TOML, but absence of an environment key does not imply an empty prefix or a default listener.
    - Obtain expected version/commit independently of the HTTP response; latest is not pinned.
    - Health and version do not prove editing, persistence, plugins or restore.
    - Reviewed against v3.1.1 source, not an installation pin or runtime test. Existing v2 installations stay on 2.x; do not point them at v3 or rename settings to migrate.
---

Globnotes is a self-hosted Markdown note-taking app where a note's title is its
path. Browse, search, and edit Obsidian vaults and nested Markdown trees in a
browser, using either Source or WYSIWYG editing. Notes are ordinary files;
application settings and the SQLite search index live separately in persistent
application state.

### Getting started

Fresh installs default to the latest stable Globnotes v3 with its source-pinned
Deno runtime on Debian 13. Open `http://<LXC-IP>/` on port **80** and complete the
setup screen immediately, before letting anyone else reach it. On the default
single-vault install, the first person to finish setup becomes its Admin.
Choose a login and password, set what
**Everybody else** can do (View, Edit or No access), and optionally add an
authenticator. No default password is installed. Plain HTTP works directly on
your LAN; no reverse proxy or TLS certificate is required.

### Configuration and backups

The `globnotes` system account runs the service. Edit `/etc/globnotes/env`
inside the container, then run `systemctl restart globnotes`. This file uses
systemd EnvironmentFile syntax, not shell syntax. Leave the separate installer
file `/opt/globnotes/runtime/release.env` alone.

| # | v3 variable | Installer default |
|---|---|---|
| 1 | `GLOBNOTES_GLOBNOTES_PATH` | `/var/lib/globnotes/notes` |
| 2 | `GLOBNOTES__METADATA_PATH` | `/var/lib/globnotes/state` |
| 3 | `GLOBNOTES__SERVER_HOST` | `0.0.0.0` |
| 4 | `GLOBNOTES__SERVER_PORT` | `80` |

v3 rejects old v2 setting names such as `GLOBNOTES_PATH`, `GLOBNOTES_INDEX_PATH`,
`GLOBNOTES_HOST` and `GLOBNOTES_PORT`. See the upstream
[configuration guide](https://github.com/alexindigo/globnotes/blob/v3.1.1/docs/configuration.md).

For the release-identity (`/_/api/config`) and fresh-setup (`/_/api/setup`)
checks, use the service's effective bind address, port and path prefix, and send
an allowed `Host` value when configured. v3 resolves defaults, the operator
TOML (which `GLOBNOTES_CONFIG` can select), then environment overrides. For
example, TOML can set `server.pathprefix = "/notes"` without
`GLOBNOTES__SERVER_PATHPREFIX`; both probe paths then start with `/notes`.
When probing from inside the container, use the matching loopback address for a
wildcard bind (`127.0.0.1` for `0.0.0.0`, `[::1]` for `::`).

Back up every vault's notes and attachments, not just `/var/lib/globnotes/notes`.
Include vault paths declared through `vaults.entries.<name>.path`
(`GLOBNOTES_<NAME>_PATH`) and vault directories created or adopted through the app
under the configured `vaults.basepath` (`GLOBNOTES__VAULTS_BASEPATH`).
Also back up the **entire state directory** and `/etc/globnotes`.
Under the state directory, `_/` holds accounts, the sign-in
signing key and instance vault records, including the registry on 3.1.
Each vault subdirectory holds its access, settings, search index, branding
and plugin data. Keep backups private; they contain
password hashes, signing keys and possibly other secrets. Stop the service or
take a consistent snapshot. Include any vault-side plugin history and any
configuration files you keep outside `/etc/globnotes`.

To choose a different v3 state directory during installation, prefix the
complete install command with `var_lxc_globnotes_metadata_path='/srv/app state'`.
This is a path inside the container; the installer does not create a host bind
mount. Prepare any mounts separately and give `globnotes` access. Keep state
separate from notes, code, configuration and Deno cache. If you move data later,
move it yourself and restart with the new settings before running `update`.

The released `deno.lock` stays root-owned and unchanged through the frozen build.
The service uses a separate generated lock in
`/opt/globnotes/runtime/dependency-lock/deno.lock`, inside a private directory owned
by `globnotes`. Deno can record approved cached plugin imports there without
making the application root writable. Each release seeds its own runtime lock
from its released dependency metadata; plugin integrity entries are not merged
between release generations. If code rollback succeeds, that generation's
runtime lock returns with its executable and source.

### Offline account recovery (v3)

As root inside the container, run `systemctl stop globnotes.service` and wait
for it to stop. `globnotes-offline` uses the stock service's account, settings
and runtime. It refuses while the service is running or if the unit has been
customized. Do not delete the identity lock to force recovery.

Choose only the operation you need:

```bash
# Set a temporary password for an existing account; keep its authenticator.
globnotes-offline account reset-password --login recovery --password-stdin \
  < /root/private/globnotes-password

# Or create an account with a temporary password and no vault access.
globnotes-offline account create --login recovery --password-stdin \
  < /root/private/globnotes-password

# Or remove a lost authenticator; keep the current password.
globnotes-offline account disable-totp --login recovery

# Grant an existing account Admin access if needed.
globnotes-offline vault grant-admin --vault globnotes --login recovery
```

For create or reset, put one password on one line in a root-only file (mode
`0600`) in a private directory inside the container. Never give a password as
an argument. Remove the file after use. Check the command result, then run
`systemctl start globnotes.service`. Change the temporary password at next
sign-in.

### Updates and existing v2 installs

Existing v2 installs stay on 2.x until a migration tool ships. Do not point a
v2 install at v3 or rename its settings to try to migrate it. This script does
not migrate older Python-based installs either.

If your container has a v3.0-era bundled updater, refresh it before updating
to v3.1. Pause scheduled updates and do not start manual updates. Let any
running update finish before refreshing. Run this as root **inside the installed
container**, not on Proxmox:

```bash
refresh_globnotes_updater() {
  local script
  script=$(curl -fsSL https://raw.githubusercontent.com/scripts-underground/proxmox/main/scripts/lxc/globnotes.sh) || return "$?"
  if [[ -z "$script" ]]; then
    printf 'Globnotes updater download was empty.\n' >&2
    return 1
  fi
  bash -c "$script" -- --refresh-updater
}
refresh_globnotes_updater
```

This replaces the `update` command without changing the service, configuration
or data. Resume scheduled updates and run `update` only after refresh succeeds.
The `update` command selects a stable release on your current major line.
On 3.1 it uses the application's launch configuration to check the effective
listener and rejects reported notes or metadata paths that overlap the Deno
cache or installer-owned paths. It verifies the running process uses that cache.
It redeploys when the selected version differs, or when a pending retry or
`update --clean` forces deployment of the same version. An ordinary current-version
check does not stop the service or rebuild. On v2 the updater reports when v3
is held back for migration. On v3 it can publish `globnotes-offline` even on a
current-version check; a helper publication error on that path does not change
the release.

During a redeploy, the installed-version marker advances only after the candidate
reports the selected version and revision and passes the remaining checks.
If code or cache replacement, candidate verification, or marker publication
fails, the updater attempts to restore the prior code, cache, marker and running
state. It does not roll back persistent user data. If it reports
`recovery incomplete`, check which steps succeeded and inspect the retained paths.

The fixed updater publishes `globnotes-offline` before retiring the previous
generation, so a helper publication failure during a redeploy also triggers
rollback. An older bundled updater can return a helper publication error after
the new release and marker are already in place and the retired trees have been
removed. In that case, verify the installed release and service state rather
than assuming a rollback. The default Deno cache is `/var/cache/globnotes`; it
can grow with plugin use.

### AI agents (MCP)

Connect a client over Streamable HTTP at `http://<LXC-IP>/_/mcp`. If you set
`GLOBNOTES__SERVER_PATHPREFIX`, include that prefix before `/_/mcp`. MCP uses
the same vault permissions as the web app: use a bearer token for named-account
access or omit it to use Everybody else access. View access offers read tools
only. See upstream [docs/mcp.md](https://github.com/alexindigo/globnotes/blob/v3.1.1/docs/mcp.md)
for tokens and per-client setup.

MCP is on by default. Set `GLOBNOTES__MCP_ENABLED=false` to turn it off.
`GLOBNOTES__MCP_RATELIMIT` sets tool calls per minute per client (default `600`;
`0` disables the limit). On a LAN, set `GLOBNOTES__SERVER_ALLOWEDHOSTS` to the
names or IP addresses you use, separated by commas, to guard against DNS
rebinding. For example: `GLOBNOTES__SERVER_ALLOWEDHOSTS=globnotes.home,192.168.1.20`.
Put these settings in `/etc/globnotes/env` and restart the service.
