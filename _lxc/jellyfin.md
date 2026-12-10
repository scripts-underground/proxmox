---
slug: jellyfin
title: Jellyfin Media Server
tags: [media-streaming]
logo: /assets/logos/jellyfin.webp
by: tteck
repo: https://github.com/jellyfin/jellyfin
site: https://jellyfin.org/
port: 8096
cpu: 2
ram: 2048
disk: 16
maintainer: tteck
deployment:
  schema_version: 1
  reviewed_against:
    installer_commit: ed0615fbb7eb7a3427c75602666be773c2de2a15
    upstreams:
      - name: core
        repo: https://github.com/jellyfin/jellyfin
        commit: 83d0d0e7f76e23e2e085c8ff67d28b772d35967d
        version: 12.4.0
      - name: packaging
        repo: https://github.com/jellyfin/jellyfin-packaging
        commit: 12a5fb713de032ee311b5ec9c2639293aa329665
      - name: docs
        repo: https://github.com/jellyfin/jellyfin.org
        commit: 28eaf163249143caf7045b44235f342591edc2da
  notes_ref: /lxc/jellyfin/
  evidence:
    jf-install: {file: scripts/lxc/jellyfin.sh, start_line: 25, end_line: 46, sha256: 7d05c6e6aba2adbae2e74a4940cc3c496f0ba5887963d68f96c9927743131e27}
    jf-configure: {file: scripts/lxc/jellyfin.sh, start_line: 48, end_line: 63, sha256: 3a684ec280acdf564c66bd3c1f0f05f9b5fa1c8fd4020a6bd5d62ad3cb9bab33}
    jf-url: {file: scripts/lxc/jellyfin.sh, start_line: 67, end_line: 72, sha256: 9f2c6ff66e12dd83f5307eaff900ab1ec86a107f050f6293bb7f243bb7d5f6a7}
    jf-update: {file: scripts/lxc/jellyfin.sh, start_line: 83, end_line: 123, sha256: 1dab406c353f9de29d99254e5d12938b687ab1f412a53f855296aa53e9e52cb0}
    jf-hardware: {file: misc/tools.func, start_line: 5958, end_line: 6104, sha256: 2776cc2563b60cb5b0112a77ba4e3779608a3620eb7b1ef27158d8fc1aaa5eb1}
    package-dependencies: {repository: packaging, file: debian/control, start_line: 11, end_line: 28}
    package-paths: {repository: packaging, file: debian/conf/jellyfin, start_line: 1, end_line: 48}
    package-unit: {repository: packaging, file: debian/conf/jellyfin.service, start_line: 1, end_line: 17}
    package-install: {repository: packaging, file: debian/jellyfin-server.postinst, start_line: 16, end_line: 108}
    network-defaults:
      - {repository: core, file: MediaBrowser.Common/Net/NetworkConfiguration.cs, start_line: 12, end_line: 139}
      - {repository: core, file: src/Jellyfin.Networking/Manager/NetworkManager.cs, start_line: 807, end_line: 853}
    https-gate: {repository: core, file: Emby.Server.Implementations/ApplicationHost.cs, start_line: 273, end_line: 277}
    discovery:
      - {repository: core, file: src/Jellyfin.Networking/AutoDiscoveryHost.cs, start_line: 20, end_line: 68}
      - {repository: core, file: Jellyfin.Server/Startup.cs, start_line: 153, end_line: 155}
    public-info:
      - {repository: core, file: Jellyfin.Api/Controllers/SystemController.cs, start_line: 87, end_line: 95}
      - {repository: core, file: Jellyfin.Api/BaseJellyfinApiController.cs, start_line: 9, end_line: 18}
      - {repository: core, file: Emby.Server.Implementations/SystemManager.cs, start_line: 111, end_line: 123}
      - {repository: core, file: Jellyfin.Server/Extensions/ApiServiceCollectionExtensions.cs, start_line: 52, end_line: 90}
      - {repository: core, file: Jellyfin.Server/Extensions/ApiServiceCollectionExtensions.cs, start_line: 125, end_line: 164}
      - {repository: core, file: MediaBrowser.Model/System/PublicSystemInfo.cs, start_line: 22, end_line: 54}
      - {repository: core, file: src/Jellyfin.Extensions/Json/JsonDefaults.cs, start_line: 30, end_line: 54}
    public-info-read-only:
      - {repository: core, file: Emby.Server.Implementations/ApplicationHost.cs, start_line: 436, end_line: 438}
      - {repository: core, file: Emby.Server.Implementations/ApplicationHost.cs, start_line: 930, end_line: 1013}
      - {repository: core, file: Emby.Server.Implementations/Devices/DeviceId.cs, start_line: 33, end_line: 38}
      - {repository: core, file: src/Jellyfin.Networking/Manager/NetworkManager.cs, start_line: 877, end_line: 1259}
    wizard:
      - {repository: core, file: MediaBrowser.Model/Configuration/BaseApplicationConfiguration.cs, start_line: 27, end_line: 31}
      - {repository: core, file: Emby.Server.Implementations/ApplicationHost.cs, start_line: 443, end_line: 459}
      - {repository: docs, file: docs/general/post-install/setup-wizard.md, start_line: 16, end_line: 27}
    metadata-path: {repository: core, file: Emby.Server.Implementations/ServerApplicationPaths.cs, start_line: 32, end_line: 38}
    transcode-path: {repository: core, file: MediaBrowser.Common/Configuration/EncodingConfigurationExtensions.cs, start_line: 29, end_line: 39}
    backup-manual: {repository: docs, file: docs/general/administration/backup-and-restore.md, start_line: 63, end_line: 101}
    backup-online: {repository: docs, file: docs/general/administration/backup-and-restore.md, start_line: 22, end_line: 47}
    backup-rollback: {repository: docs, file: docs/general/administration/backup-and-restore.md, start_line: 12, end_line: 14}
    core-version: {repository: core, file: SharedVersion.cs, start_line: 1, end_line: 4}
  effects:
    - id: official-packages
      kind: install
      context: guest
      phase: install
      hook: install_script
      condition: repository_and_apt_install_succeed
      summary: Add the repo.jellyfin.org repository/key for the guest OS/codename and install libjemalloc2 and the unpinned jellyfin metapackage; reviewed packaging depends on server, web and jellyfin-ffmpeg8. No source build or Docker installation is declared here.
      evidence: [jf-install, package-dependencies]
    - id: server-runtime
      kind: runtime
      context: guest
      phase: install
      hook: install_script
      condition: official_package_selected_by_apt
      summary: Native package-installed Jellyfin server; reviewed core identity is not a pin on the package selected by apt.
      runtime: {name: jellyfin, version_policy: moving, reviewed_version: 12.4.0, used_for: [runtime]}
      evidence: [jf-install, package-unit, core-version]
    - id: ffmpeg-runtime
      kind: runtime
      context: guest
      phase: install
      hook: install_script
      condition: official_package_dependencies_installed
      summary: Package-supplied Jellyfin FFmpeg at /usr/lib/jellyfin-ffmpeg/ffmpeg; installer links ffmpeg and ffprobe into /usr/bin. Exact FFmpeg version depends on apt selection.
      runtime: {name: jellyfin-ffmpeg, version_policy: moving, used_for: [runtime]}
      evidence: [jf-install, package-dependencies, package-paths]
    - id: optional-gpu-userspace
      kind: install
      context: guest
      phase: install
      hook: install_script
      condition: gpu_enabled_and_selected_mapped_device_detected
      summary: Invoke setup_hwaccel for jellyfin; enabled mapped GPUs select vendor userspace helpers and device permissions. NVIDIA driver libraries are a conditional prompt/override path, not an unconditional install or proof of accelerated playback.
      evidence: [jf-install, jf-hardware]
    - id: package-service-and-logs
      kind: install
      context: guest
      phase: install
      hook: install_script
      condition: completed_install
      summary: Package owns the jellyfin account and systemd unit with /etc/default/jellyfin. Installer configures daily log rotation, adjusts /etc/jellyfin ownership and restarts jellyfin; the empty script AST unit inventory does not mean no service.
      evidence: [jf-configure, package-unit, package-install]
    - id: apt-update
      kind: update
      context: guest
      phase: update
      hook: update_script
      condition: existing_installation_and_update_invoked
      summary: Refresh repository and libjemalloc2, run apt upgrade, install jellyfin and refresh FFmpeg links. Non-Ubuntu guests additionally take the Intel compute/IGC dependency update branch; this is not limited to a Jellyfin-only package upgrade.
      evidence: [jf-update]
  listeners:
    - id: http
      protocol: http
      primary: true
      bind_default: 0.0.0.0
      port_default: 8096
      condition: service_running_with_default_ipv4_network_configuration
      evidence: [jf-url, network-defaults]
    - id: https
      protocol: https
      primary: false
      bind_default: 0.0.0.0
      port_default: 8920
      condition: operator_enables_https_with_valid_certificate_not_enabled_by_default
      evidence: [network-defaults, https-gate]
    - id: client-discovery
      protocol: udp
      primary: false
      bind_default: 0.0.0.0
      port_default: 7359
      condition: service_running_with_default_autodiscovery_enabled_and_udp_bind_succeeds
      evidence: [network-defaults, discovery, package-paths]
  first_run:
    condition: fresh_configuration_without_configured_administrator
    setup_required: true
    default_password: not_provisioned
    action: Human completes the startup wizard, chooses administrator credentials and media library locations. No application password is supplied by this installer; setup/account creation is not verification.
    evidence: [jf-install, jf-configure, wizard]
  verification:
    - id: service
      kind: service_status
      context: guest
      intent: read_only
      manager: systemd
      unit: jellyfin.service
      expected: {active: active}
      condition: completed_install_or_normally_running_deployment
      evidence: [jf-configure, package-unit]
    - id: public-system-info
      kind: http_get
      context: guest
      intent: read_only
      method: GET
      listener: http
      path: /System/Info/Public
      authentication: not_required
      expected_status: 200
      condition: core_startup_complete_default_empty_base_url_and_standard_application_json_response
      json:
        - {pointer: /Version, op: type, value: string}
        - {pointer: /StartupWizardCompleted, op: type, value: boolean}
      evidence: [public-info, public-info-read-only, network-defaults]
    - id: fresh-wizard-state
      kind: http_get
      context: guest
      intent: read_only
      method: GET
      listener: http
      path: /System/Info/Public
      authentication: not_required
      expected_status: 200
      condition: core_startup_complete_fresh_configuration_no_configured_administrator_default_empty_base_url_and_standard_application_json_response
      json:
        - {pointer: /StartupWizardCompleted, op: equals, value: false}
      evidence: [public-info, public-info-read-only, wizard, network-defaults]
  persistence:
    - id: config
      path: {default: /etc/jellyfin, override_env: JELLYFIN_CONFIG_DIR}
      role: essential
      sensitive: true
      backup: required
      contents: Application configuration, including startup/network/encoding settings; preserve the effective config directory with data.
      evidence: [package-paths, backup-manual]
    - id: data
      path: {default: /var/lib/jellyfin, override_env: JELLYFIN_DATA_DIR}
      role: essential
      sensitive: true
      backup: required
      contents: Entire application data tree, including database state and internal metadata; not the user-selected media libraries. Reviewed built-in backup archives default to data/backups beneath this root.
      evidence: [package-paths, metadata-path, backup-manual, backup-online, wizard]
    - id: metadata
      path: {default: /var/lib/jellyfin/metadata, fallback_root: data, fallback_relative: metadata}
      role: essential
      backup: required
      contents: Default internal metadata directory within data; retain it in the complete data backup rather than treating the entire tree as a disposable scan cache. Effective internal metadata location can differ.
      evidence: [package-paths, metadata-path, backup-manual, backup-online]
    - id: service-config
      path: {default: /etc/default/jellyfin}
      role: essential
      sensitive: true
      backup: required
      contents: Package service environment and path/FFmpeg options; preserve local overrides without exposing their values.
      evidence: [package-paths, package-unit]
    - id: cache
      path: {default: /var/cache/jellyfin, override_env: JELLYFIN_CACHE_DIR}
      role: rebuildable_with_caveat
      backup: operator_choice
      contents: Package cache root, separate from essential data/config; regenerated cache is not a replacement for databases or metadata. Contains default transient transcode output; do not infer live deletion safety from its name.
      evidence: [package-paths, transcode-path, backup-manual]
    - id: logs
      path: {default: /var/log/jellyfin, override_env: JELLYFIN_LOG_DIR}
      role: rebuildable_with_caveat
      sensitive: true
      backup: operator_choice
      contents: Application logs subject to installer log rotation; new logs can be generated but historical diagnostic/audit records cannot be reconstructed.
      evidence: [package-paths, jf-configure]
    - id: transcodes
      path: {default: /var/cache/jellyfin/transcodes, fallback_root: cache, fallback_relative: transcodes}
      role: temporary
      backup: not_required
      contents: Default encoding temporary output when TranscodingTempPath is unset; may be in use by active playback. Classification is not permission to delete it.
      evidence: [package-paths, transcode-path]
  backup:
    include: [config, data, metadata, service-config]
    consistency: Upstream manual backup requires stopping Jellyfin before copying complete effective data and config directories; authorize service interruption separately. Built-in online backup is a distinct operation, available since 10.11, recommended during low activity with no active scan.
    additional: Resolve media libraries, media-adjacent files, external metadata and service overrides separately. Built-in backup selections are not a full media backup. Preserve version-matched backups before upgrades; downgrade requires restoring compatible state, not just replacing binaries.
    evidence: [backup-manual, backup-online, backup-rollback, package-paths, wizard]
  cleanup:
    automatic: false
    preserve: [config, data, metadata, service-config]
    guidance: Preserve effective application state and independently chosen media/mounts. Cache, log and transcode roles are not deletion authorization; inspect active use, overrides and ownership before any separately authorized cleanup. No uninstall or container/media removal is authorized by this metadata.
    evidence: [backup-manual, package-paths, transcode-path, wizard]
  unknowns:
    - Apt selects moving official packages; the exact installed server, web, FFmpeg and driver versions and their release-to-packaging build identity require independent inspection. Reviewed core 12.4.0 is not an installation pin or fresh deployment proof.
    - Effective media libraries, external mounts, media-adjacent files, relocated metadata, backup destinations and service overrides are operator-chosen; no complete storage inventory or restore recipe is inferred.
    - Effective bind addresses, ports, BaseUrl and TLS settings may differ. HTTP probes here require an empty BaseUrl and standard PascalCase application/json; adapt only after inspecting effective settings, without assuming redirect safety.
    - UDP 1900/DLNA and plugin listeners are not declared as default package listeners; plugin configuration and guest-template services require separate inspection. This is not an exhaustive socket inventory.
    - GPU availability, selected vendor helper results, host passthrough configuration and actual accelerated playback remain unverified; invoking setup_hwaccel alone does not prove them.
    - Public-info probes apply only after core startup has cached SystemId; the underlying lazy device ID getter can persist a new ID before initialization. Service/HTTP results do not prove playback, transcoding, library scanning, persistence after restart or backup restore.
---

Jellyfin is a free and open-source media server and suite of multimedia applications designed to organize, manage, and share digital media files to networked devices.

## Notes

- With Privileged/Unprivileged Hardware Acceleration Support
- FFmpeg path: /usr/lib/jellyfin-ffmpeg/ffmpeg
- For NVIDIA graphics cards, you'll need to install the same drivers in the container that you did on the host. In the container, run the driver installation script and add the CLI arg --no-kernel-module
- Log rotation is configured in /etc/logrotate.d/jellyfin. To reduce verbosity, change MinimumLevel in /etc/jellyfin/logging.json to Warning or Error (disables fail2ban auth logging).

## Links

- [GitHub](https://github.com/jellyfin/jellyfin)
