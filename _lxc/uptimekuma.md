---
slug: uptimekuma
title: Uptime Kuma
tags: [analytics, monitoring]
logo: /assets/logos/uptimekuma.webp
by: tteck
repo: https://github.com/louislam/uptime-kuma
site: https://uptime.kuma.pet/
port: 80
cpu: 1
ram: 1024
disk: 4
maintainer: tteck
deployment:
  schema_version: 1
  reviewed_against:
    installer_commit: ed0615fbb7eb7a3427c75602666be773c2de2a15
    application:
      repo: https://github.com/louislam/uptime-kuma
      commit: 4433aba09a1a4cf8ec13141f2a73436ab87a2366
      version: 2.5.11
  notes_ref: /lxc/uptimekuma/
  evidence:
    uk-install: {file: scripts/lxc/uptimekuma.sh, start_line: 18, end_line: 32, sha256: 9f19da6134302f02d1a0f25836f8126c882d5116ad5a4ad7a8e0176d3b11b4e5}
    uk-unit: {file: scripts/lxc/uptimekuma.sh, start_line: 34, end_line: 52, sha256: e187ef610de6db7bd08d5720a721eb24d905eba83f2e9e07aebd15a6c1bab452}
    uk-update: {file: scripts/lxc/uptimekuma.sh, start_line: 62, end_line: 96, sha256: 97f508db9ddd5878b9c50a0ba20001b5a47bf3e9032634cec6a36cce911c22fe}
    uk-release:
      - {file: misc/tools.func, start_line: 4520, end_line: 4547, sha256: 9f3ab8a8a4a8ba7687edbbd9b1538eac216cc939a3c59bf0ab89834ebe8ae970}
      - {file: misc/tools.func, start_line: 4585, end_line: 4615, sha256: 6493bf22f01e3254545c8518a282435a2aa6c9900794ffb432fa5ad17c28b899}
      - {file: misc/tools.func, start_line: 4923, end_line: 4937, sha256: 83936f34a266bdddd6bdceab2665645b3a2da67b8e36f4afe343c004391a745b}
    uk-node: {file: misc/tools.func, start_line: 8027, end_line: 8112, sha256: 82f898fd275e0938775a94c1f8cfa16ca791bd08804ce4589991d5d89097abcd}
    uk2511-package:
      - {repository: application, file: package.json, start_line: 1, end_line: 28}
      - {repository: application, file: package.json, start_line: 47, end_line: 48}
    uk2511-dist: {repository: application, file: extra/download-dist.js, start_line: 1, end_line: 68}
    uk2511-listener: {repository: application, file: server/config.js, start_line: 1, end_line: 24}
    uk2511-http: {repository: application, file: server/uptime-kuma-server.js, start_line: 83, end_line: 100}
    uk2511-db-setup: {repository: application, file: server/setup-database.js, start_line: 66, end_line: 128}
    uk2511-setup-get: {repository: application, file: server/setup-database.js, start_line: 136, end_line: 168}
    uk2511-main-get: {repository: application, file: server/server.js, start_line: 213, end_line: 294}
    uk2511-get-cors: {repository: application, file: server/util-server.js, start_line: 615, end_line: 636}
    uk2511-account:
      - {repository: application, file: server/server.js, start_line: 701, end_line: 735}
      - {repository: application, file: server/server.js, start_line: 1873, end_line: 1898}
    uk2511-data: {repository: application, file: server/database.js, start_line: 130, end_line: 170}
    uk2511-db-config: {repository: application, file: server/database.js, start_line: 199, end_line: 228}
    uk2511-sensitive: {repository: application, file: server/server.js, start_line: 854, end_line: 874}
    uk2511-dotenv: {repository: application, file: server/server.js, start_line: 14, end_line: 15}
    uk2511-sqlite:
      - {repository: application, file: server/database.js, start_line: 449, end_line: 475}
      - {repository: application, file: server/database.js, start_line: 769, end_line: 808}
      - {repository: application, file: server/server.js, start_line: 1980, end_line: 2018}
    uk2511-monitor-start: {repository: application, file: server/server.js, start_line: 1952, end_line: 1972}
    uk2511-readme: {repository: application, file: README.md, start_line: 76, end_line: 126}
  effects:
    - id: node-runtime
      kind: runtime
      context: guest
      phase: install
      hook: install_script
      condition: default_repository_and_successful_install
      summary: Native Node.js major 22 is requested by the installer, not derived from upstream's >=20.4.0 requirement. The helper uses NodeSource with moving minor/patch packages; npm start runs server/server.js as root.
      runtime: {name: nodejs, version_policy: explicit, reviewed_version: '22 (major only)', used_for: [build, runtime]}
      evidence: [uk-install, uk-node, uk-unit, uk2511-package]
    - id: production-dependencies-and-dist
      kind: build
      context: guest
      phase: install
      hook: install_script
      condition: release_tarball_deployed
      summary: Install Chromium, run npm ci --omit dev, then download-dist. The reviewed download script downloads/extracts the prebuilt frontend asset matching package.json version; the installer does not invoke the Vite build script. Chromium is symlinked into the app directory.
      evidence: [uk-install, uk-unit, uk2511-package, uk2511-dist]
    - id: root-systemd-service
      kind: install
      context: guest
      phase: install
      hook: install_script
      condition: dependencies_and_distribution_installed
      summary: Write, enable and start uptime-kuma.service with Restart=always, root user, /opt/uptime-kuma working directory and PORT=80. Upstream creates data directories and initializes/migrates the selected database at startup; existing active monitors resume.
      evidence: [uk-unit, uk2511-data, uk2511-main-get, uk2511-account, uk2511-monitor-start]
    - id: in-place-update
      kind: update
      context: guest
      phase: update
      hook: update_script
      condition: existing_app_directory
      summary: Run Node.js 22 setup and ensure Chromium before checking for a newer release. On an available update, stop the service, deploy the release in place, run npm install --omit dev and download-dist, then start the service. No app-level rollback or HTTP identity check is present; the release helper writes its version marker before npm/dist/start complete.
      evidence: [uk-update, uk-node, uk-release, uk2511-dist]
  listeners:
    - id: http
      protocol: http
      primary: true
      bind_default: 'unspecified host: :: when IPv6 is available, otherwise 0.0.0.0 (all interfaces)'
      port_default: 80
      configuration: {file: /etc/systemd/system/uptime-kuma.service, host_key: UPTIME_KUMA_HOST, port_key: UPTIME_KUMA_PORT}
      condition: unmodified_installer_unit_and_no_host_port_or_tls_overrides
      evidence: [uk-unit, uk2511-listener, uk2511-http]
  first_run:
    condition: fresh_data_without_database_configuration_or_database_environment_override
    setup_required: true
    default_password: not_provisioned
    action: Human first chooses a database in the database setup page, then creates the administrator account when the user table is empty. Database selection and account creation are writes, not verification probes.
    evidence: [uk-install, uk-unit, uk2511-db-setup, uk2511-main-get, uk2511-account]
  verification:
    - id: service
      kind: service_status
      context: guest
      intent: read_only
      manager: systemd
      unit: uptime-kuma.service
      expected: {active: active, enabled: enabled}
      condition: completed_install_or_normally_running_deployment
      evidence: [uk-unit]
    - id: database-setup-state
      kind: http_get
      context: guest
      intent: read_only
      method: GET
      listener: http
      path: /setup-database-info
      authentication: not_required
      expected_status: 200
      json:
        - {pointer: /runningSetup, op: type, value: boolean}
        - {pointer: /needSetup, op: type, value: boolean}
      condition: reviewed_release_setup_or_main_server_listening_not_migration_server
      evidence: [uk2511-setup-get, uk2511-main-get, uk2511-get-cors]
    - id: fresh-database-setup
      kind: http_get
      context: guest
      intent: read_only
      method: GET
      listener: http
      path: /setup-database-info
      authentication: not_required
      expected_status: 200
      json:
        - {pointer: /runningSetup, op: equals, value: false}
        - {pointer: /needSetup, op: equals, value: true}
      condition: fresh_data_without_database_override_and_no_setup_submission
      evidence: [uk2511-db-setup, uk2511-setup-get, uk2511-get-cors]
    - id: database-initialized
      kind: http_get
      context: guest
      intent: read_only
      method: GET
      listener: http
      path: /setup-database-info
      authentication: not_required
      expected_status: 200
      json:
        - {pointer: /runningSetup, op: equals, value: false}
        - {pointer: /needSetup, op: equals, value: false}
      condition: main_server_ready_after_database_initialization_not_proof_of_administrator_setup
      evidence: [uk2511-main-get, uk2511-get-cors, uk2511-account]
  persistence:
    - id: app-data
      path: {default: /opt/uptime-kuma/data, override_env: DATA_DIR}
      role: essential
      sensitive: true
      backup: required
      contents: Entire effective data directory; SQLite kuma.db and any WAL/SHM companions, db-config.json (possibly database credentials), uploads, screenshots and Docker TLS material. Database holds account/authentication and monitor settings, including configured secrets; external MariaDB data is separate.
      evidence: [uk-unit, uk2511-data, uk2511-db-config, uk2511-db-setup, uk2511-account, uk2511-sensitive, uk2511-sqlite]
    - id: service-config
      path: {default: /etc/systemd/system/uptime-kuma.service}
      role: essential
      sensitive: true
      backup: required
      contents: Installer's service definition and any operator changes; preserve separately created systemd drop-ins as well. Environment overrides can contain sensitive deployment settings.
      evidence: [uk-unit, uk2511-listener, uk2511-db-setup]
    - id: optional-dotenv
      path: {default: /opt/uptime-kuma/.env}
      role: essential
      sensitive: true
      backup: required
      contents: Preserve if operator-created; upstream loads .env from the working directory. The installer does not provision this file. It may override data, database and listener settings; do not disclose values to agents.
      evidence: [uk-install, uk-unit, uk2511-dotenv, uk2511-listener, uk2511-data, uk2511-db-setup]
    - id: application-tree
      path: {default: /opt/uptime-kuma}
      role: release_artifacts
      sensitive: true
      backup: operator_choice
      contents: Release source plus installed node_modules, downloaded dist and Chromium symlink. Code/dependencies/frontend can be reacquired only with matching sources and available downloads. This mixed root also CONTAINS essential data and optional .env; never treat the entire directory as disposable.
      evidence: [uk-install, uk-unit, uk-release, uk2511-dist, uk2511-data, uk2511-dotenv]
    - id: production-dependencies
      path: {default: /opt/uptime-kuma/node_modules, fallback_root: application-tree, fallback_relative: node_modules}
      role: rebuildable_with_caveat
      sensitive: false
      backup: operator_choice
      contents: Production npm dependencies installed from the release. Reinstallation requires matching manifests, available packages and compatible native dependencies; removing this directory prevents normal startup until rebuilt. Not a cleanup authorization.
      evidence: [uk-install, uk-update, uk2511-package]
    - id: installer-marker
      path: {default: /root/.uptime-kuma}
      role: installer_bookkeeping
      sensitive: false
      backup: deployment_recovery
      contents: HOME-based release helper version marker under normal root invocation; not application state or proof that dependency installation and service startup succeeded.
      evidence: [uk-install, uk-update, uk-release]
  backup:
    include: [app-data, service-config, optional-dotenv]
    consistency: SQLite uses WAL. Require quiesced writers and a consistent copy of the complete effective data directory, including any remaining WAL files, not a live copy of kuma.db alone. The reviewed graceful shutdown path attempts a WAL checkpoint but does not check its result. Verify that the separately authorized shutdown completed before copying. No online-backup command or restore recipe is asserted here.
    additional: Preserve operator-created service drop-ins and external secret/certificate files if used. A selected external MariaDB needs its own separately verified consistent backup; local data/config alone is insufficient. The reviewed release README documents non-Docker installation but no backup procedure; it does not establish a live-copy method.
    evidence: [uk-unit, uk2511-data, uk2511-db-config, uk2511-db-setup, uk2511-sqlite, uk2511-readme]
  cleanup:
    automatic: false
    preserve: [app-data, service-config, optional-dotenv]
    guidance: Preserve effective data/configuration and any external database before removal. Essential data is nested inside the release tree. Upstream download-dist rotates/removes its own dist-backup; that does not authorize deleting app data, the app tree, mounts or the container. This is a preservation boundary, never removal authorization.
    evidence: [uk-unit, uk2511-data, uk2511-db-config, uk2511-dotenv, uk2511-dist]
  unknowns:
    - Moving latest or var_appversion and var_lxc_git_repo overrides can select sources other than reviewed 2.5.11; the metadata does not pin installation. Exact deployed release/commit and Node/npm/Chromium versions require local inspection.
    - Effective bind, TLS, port and data paths depend on CLI, environment, .env and service overrides. Upstream port precedence is CLI, UPTIME_KUMA_PORT, PORT, then 3001; installer sets only PORT=80. UPTIME_KUMA_HOST falls back to HOST when CLI host is absent.
    - Template services, auxiliary/migration/debug listeners, mount ownership and operator-added paths are not exhaustively inventoried.
    - The setup-info GET reports database setup only, not administrator/account setup, version identity, monitor execution, notifications, durability or restore success. No released read-only HTTP account-state/version probe was established.
    - Database choice is operator-controlled. External or explicitly enabled embedded MariaDB requires separate storage and backup review; no MariaDB backup recipe or additional root is inferred here.
    - No released online SQLite backup procedure or tested restore was established. Shutdown/checkpoint behavior is source-reviewed, not a fresh deployment or backup proof.
    - Native dependency build/fallback behavior, npm lifecycle effects and download availability are not exhaustively reviewed; the installer itself downloads frontend dist rather than invoking Vite build.
    - Update failure recovery and data preservation under CLEAN_INSTALL or other framework overrides are not established; do not infer transactional rollback from service restart commands.
---
Self-hosted monitoring tool with status page. Track uptime of websites, applications, and services with real-time alerts.
## Links
- [Website](https://uptime.kuma.pet/)
- [GitHub](https://github.com/louislam/uptime-kuma)
