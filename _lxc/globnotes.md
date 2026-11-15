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
    installer_commit: 8fc16080ebcb4d9d8809a5d64e158c862ade9e20
    application:
      repo: https://github.com/alexindigo/globnotes
      commit: 4ae61de1c5c6cb58a2297ecf2a0677e3a45fd3af
      version: 2.6.0
  notes_ref: /lxc/globnotes/
  evidence:
    gn-download: {file: scripts/lxc/globnotes.sh, start_line: 103, end_line: 134, sha256: b1f4fa0d2f1f3632b71794ce1394c4351d2a95c5dab03b813f03f7a3231711c8}
    gn-build: {file: scripts/lxc/globnotes.sh, start_line: 136, end_line: 163, sha256: c5661d321b539618197d486f78122834c39440dfaa175c617ba0dabc948bb726}
    gn-paths:
      - {file: scripts/lxc/globnotes.sh, start_line: 19, end_line: 69, sha256: 6e11e9be519ef9d26e1cefc6b258fb023a8a6e1d714e26221e8578ec92da6152}
      - {file: scripts/lxc/globnotes.sh, start_line: 177, end_line: 192, sha256: 95a23c44234b3d735d6464f1e91693a1dee00885f1147d0e2f0e6c5976da4fb0}
    gn-install: {file: scripts/lxc/globnotes.sh, start_line: 177, end_line: 239, sha256: c1f8d21eb68e726c29ae9801899117677f355d6ed36639f0b1571668a8862f0e}
    gn-env-unit: {file: scripts/lxc/globnotes.sh, start_line: 200, end_line: 239, sha256: f945a89d67f9237516e64270d22f02a470a392db759bb72067cf985fc5652fdd}
    gn-health: {file: scripts/lxc/globnotes.sh, start_line: 165, end_line: 174, sha256: 7e1235918be4e3cf84d4627151fafc8d57e22ba61be87a3695a92ddaeb150adf}
    gn-marker:
      - {file: scripts/lxc/globnotes.sh, start_line: 240, end_line: 245, sha256: d30b57f92156c34fca9ceb51dfb51705917f7d718a1f12b16470fd5d0c705fb2}
      - {file: scripts/lxc/globnotes.sh, start_line: 458, end_line: 460, sha256: 84381ee256fa9b4d7d4bab3d00d92b6d558b9d36f066dddcd7395fbc8e15a687}
      - {file: scripts/lxc/globnotes.sh, start_line: 539, end_line: 574, sha256: 91d6073fe68e11a7f62a75bdae62ac4fafb037995eda0d37b4fe38db1842d4f0}
    gn-update: {file: scripts/lxc/globnotes.sh, start_line: 468, end_line: 594, sha256: 243f3272abfcb35f80e2a0c9c7d63eaaf936dabcd8b511386ce5d0f5d2eded34}
    gn-notes: {file: _lxc/globnotes.md, start_line: 208, end_line: 288, sha256: 1c07a66882c0996c3b56c68f9743b664cc21c2af440dc33fe6fd11311dac8857}
    gn260-dockerfile: {repository: application, file: Dockerfile, start_line: 7, end_line: 33}
    gn260-config:
      - {repository: application, file: server/config.ts, start_line: 197, end_line: 207}
      - {repository: application, file: server/config.ts, start_line: 237, end_line: 246}
      - {repository: application, file: server/config.ts, start_line: 380, end_line: 412}
    gn260-endpoint: {repository: application, file: server/api/endpoints/_/api/config/get.ts, start_line: 9, end_line: 29}
    gn260-brand: {repository: application, file: server/brand.ts, start_line: 31, end_line: 56}
    gn260-version: {repository: application, file: server/version.ts, start_line: 17, end_line: 56}
    gn260-state: {repository: application, file: README.md, start_line: 167, end_line: 215}
  effects:
    - id: native-deno
      kind: runtime
      context: guest
      phase: install
      hook: install_script
      condition: selected_release_validates
      summary: Native Deno; exact version comes from matching build/runtime pins in the selected release Dockerfile, not Docker installation.
      runtime: {name: deno, version_policy: release_source_pin, reviewed_version: 2.9.6, used_for: [build, runtime]}
      evidence: [gn-download, gn260-dockerfile]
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
      condition: newer_selected_stable_release
      summary: Validate download, stop service, copy effective cache independently, rebuild/publish code/cache, check version/revision before marker; attempt restoration on failure without rolling persistent data back.
      evidence: [gn-update, gn-notes]
  listeners:
    - id: http
      protocol: http
      primary: true
      bind_default: 0.0.0.0
      port_default: 80
      configuration: {file: /etc/globnotes/env, host_key: GLOBNOTES_HOST, port_key: GLOBNOTES_PORT, prefix_key: GLOBNOTES_PATH_PREFIX}
      condition: service_running
      evidence: [gn-env-unit]
  first_run:
    condition: fresh_state_and_no_auth_override
    setup_required: true
    default_password: not_provisioned
    action: Human chooses authentication in the setup wizard; account creation is not a read-only probe.
    evidence: [gn-notes, gn260-config, gn260-endpoint]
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
      path_prefix_from: GLOBNOTES_PATH_PREFIX
      authentication: not_required
      expected_status: 200
      json:
        - {pointer: /version, op: equals_expected, expected_from: selected_release.version}
        - {pointer: /revision, op: equals_expected, expected_from: selected_release.commit}
        - {pointer: /setupRequired, op: type, value: boolean}
      evidence: [gn-health, gn260-endpoint, gn260-brand, gn260-version]
    - id: fresh-setup
      kind: http_get
      method: GET
      context: guest
      intent: read_only
      listener: http
      path: /_/api/config
      path_prefix_from: GLOBNOTES_PATH_PREFIX
      condition: fresh_state_and_no_auth_override
      authentication: not_required
      expected_status: 200
      json:
        - {pointer: /setupRequired, op: equals, value: true}
        - {pointer: /authType, op: equals, value: null}
      evidence: [gn260-config, gn260-endpoint]
  persistence:
    - id: notes
      path: {default: /var/lib/globnotes/notes, override_env: GLOBNOTES_PATH}
      role: essential
      sensitive: true
      backup: required
      contents: Notes, attachments, hidden files and vault-side plugin backup material.
      evidence: [gn-env-unit, gn-notes, gn260-state]
    - id: app-state
      path: {default: /var/lib/globnotes/notes/.globnotes, fallback_root: notes, fallback_relative: .globnotes, override_env: GLOBNOTES_INDEX_PATH, install_input: var_lxc_globnotes_index_path}
      role: essential
      sensitive: true
      backup: required
      contents: Entire directory including config.json/authentication, index.sqlite and WAL/SHM companions, brand/, plugins/, plugins.json and other core state.
      evidence: [gn-paths, gn-notes, gn260-config, gn260-state]
    - id: operator-config
      path: {default: /etc/globnotes/env}
      role: essential
      sensitive: true
      backup: required
      contents: systemd EnvironmentFile, not a shell script; preserve deployment settings without exposing their values to agents.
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
      contents: HOME-based installed-version marker under normal root invocation; not the vault's .globnotes state directory.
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
    evidence: [gn-notes, gn260-state]
  cleanup:
    automatic: false
    preserve: [notes, app-state, operator-config]
    guidance: Updater removes only its own staging/retired trees after successful processing. Inspect retained recovery paths; never generalize this into a directory sweep or app-data deletion command.
    evidence: [gn-update, gn-notes]
  unknowns:
    - Guest template services and other listeners are not exhaustively known.
    - Effective paths, host, port, prefix, auth overrides and plugin destinations need local inspection.
    - Selected release version/commit must be obtained independently of the HTTP response under test; future latest identity remains unresolved.
    - HTTP identity/service state do not prove editing, persistence across restart, plugin function or backup restore.
    - Latest selection can move beyond reviewed release 2.6.0; local source review is not a fresh installation test.
---

Globnotes is a self-hosted Markdown note-taking app where a note's title is its
path. Browse, search, and edit Obsidian vaults and nested Markdown trees in a
browser, using either Source or WYSIWYG editing. Notes are ordinary files;
application settings and the SQLite search index live separately in persistent
application state.

### Getting started

The script installs the released application natively with its source-pinned
Deno runtime on Debian 13. Open `http://<LXC-IP>/` on port **80** and complete the
first-run setup wizard to choose authentication. No default application password
is provisioned. Plain HTTP works directly; a reverse proxy or TLS certificate is
not an installation prerequisite.

The service runs as the dedicated `globnotes` account. Its source and runtime are
in `/opt/globnotes`, while the notes vault is `/var/lib/globnotes/notes`.
Configure the service through `/etc/globnotes/env`, then restart it with
`systemctl restart globnotes`. This is a systemd **EnvironmentFile**, not a shell
script. The installer-owned revision file in `/opt/globnotes/runtime/release.env`
is separate from operator settings.

The released `deno.lock` stays root-owned and unchanged through the frozen build.
The service uses a separate generated lock in
`/opt/globnotes/runtime/dependency-lock/deno.lock`, inside a private directory owned
by `globnotes`. Deno can record approved cached plugin imports there without
making the application root writable. Each release seeds its own runtime lock
from its released dependency metadata; plugin integrity entries are not merged
between release generations. Code rollback restores that generation's runtime
lock along with its executable and source.

### Choosing a persistent application-state directory

By default, state is stored in `/var/lib/globnotes/notes/.globnotes`, the
application's hidden directory inside the notes vault. To select a separate
directory at installation, prefix the complete install command with
`GLOBNOTES_INDEX_PATH`:

```bash
GLOBNOTES_INDEX_PATH=/var/lib/globnotes/state bash -c "$(curl -fsSL https://raw.githubusercontent.com/scripts-underground/proxmox/main/scripts/lxc/globnotes.sh)"
```

Paths with spaces can be quoted normally:

```bash
GLOBNOTES_INDEX_PATH='/var/lib/globnotes/app state' bash -c "$(curl -fsSL https://raw.githubusercontent.com/scripts-underground/proxmox/main/scripts/lxc/globnotes.sh)"
```

This is a path **inside the LXC**. It does not create a Proxmox host bind mount or
map a NAS directory. Prepare any mounts separately and give the `globnotes`
account read/write/traverse access inside the container. Missing directories are
created for that account; existing notes, mounts and their ownership are
preserved. Use an absolute state path disjoint from the notes vault (apart from
the default `.globnotes`), code, configuration and Deno cache. The installer
rejects overlapping locations before installation effects.

An explicit state location is saved in `/etc/globnotes/env` and retained through
updates. Changing it later is an operator-managed relocation: the updater does
not copy or relocate state. Apply persistent-root configuration changes to the
service before running an update.

### Persistence, backups and updates

Back up both the **notes vault** and the **entire application-state directory**.
Despite its name, `GLOBNOTES_INDEX_PATH` contains persistent authentication and
settings, SQLite database/WAL/SHM files, branding, custom plugins and their core
state. It is not a disposable search cache. Preserve `/etc/globnotes/env` with
your deployment configuration. Take consistent backups with the service stopped
or an appropriate filesystem/database snapshot.

The built-in backup plugin also keeps vault-side history and ledger files.
Moving core state does not move all plugin-related material out of the vault;
include those vault-side files in backups as well.

Run `update` inside the LXC to install a newer published stable release. Updates
preserve notes, state and operator environment, and replace the complete built
code/runtime tree. Source and runtime downloads are validated first. The service
then stops while an independent copy of the effective `DENO_DIR` cache is prepared
and the new release is built. Cached plugin imports are retained; cache size can
grow with plugin use. The default cache is `/var/cache/globnotes`.

A no-update check does not stop the service. A failed build or publication restores
the prior code/cache and prior running state; persistent user data is never rolled
back over new writes. The installed-version marker advances only after the new
service reports the selected version and revision. Successful updates immediately
remove their own retired code/cache trees. An incomplete recovery reports retained
recovery paths for inspection.

This script creates fresh native-Deno installations and updates that layout. It
does not migrate older Python-based installations or their data.
