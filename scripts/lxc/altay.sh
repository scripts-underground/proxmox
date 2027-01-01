#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2026 scripts-underground.org
# Author: Alex Indigo (alexindigo)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://github.com/alexindigo/altay

APP="Altay"
var_tags="${var_tags:-calendar;contacts;dav;family}"
var_cpu="${var_cpu:-1}"
var_ram="${var_ram:-512}"
var_disk="${var_disk:-4}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_unprivileged="${var_unprivileged:-1}"
var_arm64="${var_arm64:-yes}"
var_lxc_tmpdir="${var_lxc_tmpdir:-/var/cache/altay/tmp}"

function install_script() {
  # Only hook bodies cross the bundle boundary; the updater has its own verifier.
  altay_stage_release() {
    local stage="$1" requested="$2" arch asset raw_tag sums_url digest reported
    local -n selected_version="$3"
    arch=$(get_system_arch dpkg x86_64 arm64) || return $?
    case "$arch" in
      x86_64 | arm64) asset="altay-linux-$arch" ;;
      *)
        msg_error "Unsupported Altay architecture: $arch"
        return 65
        ;;
    esac
    HOME="$stage" FORCE_DEPLOY=1 var_appversion='' USE_ORIGINAL_FILENAME=false \
      fetch_and_deploy_gh_release altay alexindigo/altay singlefile "$requested" "$stage" "$asset" '' "$stage/release.json" || return $?
    raw_tag=$(jq -er '.tag_name | strings | select(length > 0)' "$stage/release.json") || return 250
    selected_version=$(_gh_version_from_tag "$raw_tag") || return $?
    sums_url=$(jq -er '[.assets[] | select(.name == "SHA256SUMS")] |
      select(length == 1) | .[0].browser_download_url | strings | select(length > 0)' "$stage/release.json") || {
      msg_error "Release $raw_tag must publish exactly one SHA256SUMS asset"
      return 250
    }
    curl_download "$stage/SHA256SUMS" "$sums_url" || return $?
    digest=$(LC_ALL=C awk -v asset="$asset" '
      $0 ~ ("(^|[[:space:]])[*]?" asset "([[:space:]]|$)") {
        count++
        if (length($1) != 64 || $1 ~ /[^[:xdigit:]]/ ||
            ($0 != $1 "  " asset && $0 != $1 " *" asset)) invalid = 1
        digest = $1
      }
      END { if (count != 1 || invalid) exit 1; print digest }
    ' "$stage/SHA256SUMS") || {
      msg_error "Release $raw_tag has no unique valid checksum for $asset"
      return 250
    }
    if ! printf '%s  %s\n' "$digest" "$stage/altay" | sha256sum --check --status; then
      msg_error "Checksum verification failed for $asset ($raw_tag)"
      return 250
    fi
    reported=$("$stage/altay" --version) || return $?
    if [[ "$reported" != "altay $selected_version" ]]; then
      msg_error "Altay executable version does not match release $raw_tag"
      return 250
    fi
  }

  altay_install_health() {
    local deadline=$((SECONDS + 120))
    until systemd-run --quiet --wait --pipe --collect --expand-environment=no \
      --property=Type=exec --property=User=altay --property=Group=altay \
      --property=WorkingDirectory=/etc/altay --property=Environment=ALTAY_INSTALLATION=service \
      "--property=Environment=$health_environment" --property=UMask=0077 \
      --property=RuntimeMaxSec=15 --property=TimeoutStopSec=5 \
      -- /usr/local/bin/altay health > /dev/null 2>&1; do
      if ((SECONDS >= deadline)); then
        msg_error "Altay health did not become ready; inspect journalctl -u altay"
        return 1
      fi
      sleep 1
    done
  }

  local stage requested version service_tmpdir health_environment status=0
  requested=$(var_appversion="${var_appversion:-${APPLICATION_VERSION:-}}" _app_release_version altay latest) || return $?
  msg_info "Installing Dependencies"
  $STD apt install -y ca-certificates curl libgcc-s1 || return $?
  msg_ok "Installed Dependencies"
  stage=$(mktemp -d "${TMPDIR:?}/altay.XXXXXX") || return $?
  altay_stage_release "$stage" "$requested" version &&
    _deploy_single_file "$stage/altay" altay /usr/local/bin altay || status=$?
  rm -rf -- "$stage" || { [[ $status != 0 ]] || status=252; }
  [[ $status == 0 ]] || return "$status"

  msg_info "Creating Service"
  if ! getent passwd altay > /dev/null; then
    useradd --system --user-group --home-dir /var/lib/altay --shell /usr/sbin/nologin altay || return $?
  fi
  install -d -m 0755 -o root -g root /etc/altay || return $?
  install -d -m 0700 -o altay -g altay /var/lib/altay /var/backups/altay || return $?
  cat << 'EOF' > /etc/altay/altay.toml
# Home settings. See https://github.com/alexindigo/altay/blob/v0.1.0/defaults/altay.toml
role = "home"
data = "/var/lib/altay"
name = ""

[https]
certificate = ""
key = ""
EOF
  chmod 0644 /etc/altay/altay.toml || return $?
  service_tmpdir=${var_lxc_tmpdir//\\/\\\\}
  service_tmpdir=${service_tmpdir//\"/\\\"}
  service_tmpdir=${service_tmpdir//%/%%}
  health_environment=$(jq -nr --arg directory "$var_lxc_tmpdir" '"TMPDIR=" + $directory | @json') || return $?
  cat << EOF > /etc/systemd/system/altay.service
[Unit]
Description=Altay calendar and contacts server
Documentation=https://github.com/alexindigo/altay
Wants=network-online.target
After=network-online.target

[Service]
User=altay
Group=altay
WorkingDirectory=/etc/altay
Environment=ALTAY_INSTALLATION=service
Environment="TMPDIR=$service_tmpdir"
StateDirectory=altay
StateDirectoryMode=0700
UMask=0077
ExecStart=/usr/local/bin/altay serve
Restart=on-failure
RestartSec=5
TimeoutStopSec=30
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
ReadWritePaths="$service_tmpdir"
PrivateTmp=yes
PrivateDevices=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectControlGroups=yes
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
RestrictSUIDSGID=yes
LockPersonality=yes

[Install]
WantedBy=multi-user.target
EOF
  chmod 0644 /etc/systemd/system/altay.service || return $?
  systemctl daemon-reload || return $?
  systemctl enable -q --now altay || return $?
  altay_install_health || return $?
  printf '%s\n' "$version" > /root/.altay || return $?
  msg_ok "Created Service"
}

function post_install_script() {
  msg_ok "Completed successfully!\n"
  echo -e "${CREATING}${GN}${APP} Home setup has been successfully initialized!${CL}"
  echo -e "${GATEWAY}${BGN}http://${IP}/${CL}"
  echo -e "${INFO}${YW}Read the latest setup code inside the container: journalctl -u altay${CL}"
  echo -e "${INFO}${YW}Use only your trusted LAN. Configure a DNS name and HTTPS certificate before adding devices; see the catalogue guide.${CL}"
}

function update_script() {
  altay_stage_release() {
    local stage="$1" requested="$2" arch asset raw_tag sums_url digest reported
    local -n selected_version="$3"
    arch=$(get_system_arch dpkg x86_64 arm64) || return $?
    case "$arch" in
      x86_64 | arm64) asset="altay-linux-$arch" ;;
      *)
        msg_error "Unsupported Altay architecture: $arch"
        return 65
        ;;
    esac
    HOME="$stage" FORCE_DEPLOY=1 var_appversion='' USE_ORIGINAL_FILENAME=false \
      fetch_and_deploy_gh_release altay alexindigo/altay singlefile "$requested" "$stage" "$asset" '' "$stage/release.json" || return $?
    raw_tag=$(jq -er '.tag_name | strings | select(length > 0)' "$stage/release.json") || return 250
    if [[ "$raw_tag" != "$requested" ]]; then
      msg_error "Checked Altay release $requested, but GitHub returned $raw_tag"
      return 250
    fi
    selected_version=$(_gh_version_from_tag "$raw_tag") || return $?
    sums_url=$(jq -er '[.assets[] | select(.name == "SHA256SUMS")] |
      select(length == 1) | .[0].browser_download_url | strings | select(length > 0)' "$stage/release.json") || {
      msg_error "Release $raw_tag must publish exactly one SHA256SUMS asset"
      return 250
    }
    curl_download "$stage/SHA256SUMS" "$sums_url" || return $?
    digest=$(LC_ALL=C awk -v asset="$asset" '
      $0 ~ ("(^|[[:space:]])[*]?" asset "([[:space:]]|$)") {
        count++
        if (length($1) != 64 || $1 ~ /[^[:xdigit:]]/ ||
            ($0 != $1 "  " asset && $0 != $1 " *" asset)) invalid = 1
        digest = $1
      }
      END { if (count != 1 || invalid) exit 1; print digest }
    ' "$stage/SHA256SUMS") || {
      msg_error "Release $raw_tag has no unique valid checksum for $asset"
      return 250
    }
    if ! printf '%s  %s\n' "$digest" "$stage/altay" | sha256sum --check --status; then
      msg_error "Checksum verification failed for $asset ($raw_tag)"
      return 250
    fi
    reported=$("$stage/altay" --version) || return $?
    if [[ "$reported" != "altay $selected_version" ]]; then
      msg_error "Altay executable version does not match release $raw_tag"
      return 250
    fi
  }

  altay_service_context() {
    local json properties record
    [[ "$(systemctl show --property=NeedDaemonReload --value altay)" == no ]] || {
      msg_error "Reload the edited Altay unit before updating"
      return 65
    }
    record=$(systemctl show --property=JoinsNamespaceOf --value altay) || return $?
    if [[ -n "$record" ]]; then
      msg_error "Unsupported Altay CLI execution context: JoinsNamespaceOf"
      return 65
    fi
    # Typed loaded properties avoid shell-evaluating systemctl's display quoting.
    # busctl's GetAll JSON format and systemd-run's property parser are native
    # systemd interfaces; systemd itself reads ordered EnvironmentFile contents.
    json=$(busctl --json=short --timeout=30 call org.freedesktop.systemd1 \
      /org/freedesktop/systemd1/unit/altay_2eservice \
      org.freedesktop.DBus.Properties GetAll s org.freedesktop.systemd1.Service) || return $?
    properties=$(jq -er '
      def value($k): if has($k) then .[$k].data else error("missing property " + $k) end;
      .data[0] |
      ["RootDirectory", "RootImage", "PAMName", "NetworkNamespacePath"][] as $k |
      select((value($k) | length) != 0) | $k
    ' <<< "$json") && {
      msg_error "Unsupported Altay CLI execution context: $properties"
      return 65
    }
    properties=$(jq -er '
      .data[0] | . as $p |
      ["BindPaths", "BindReadOnlyPaths", "TemporaryFileSystem", "MountImages",
       "ExtensionImages", "ExtensionDirectories", "LoadCredential",
       "LoadCredentialEncrypted", "SetCredential", "SetCredentialEncrypted"][] as $k |
      select(($p[$k].data // [] | length) != 0) | $k
    ' <<< "$json") && {
      msg_error "Unsupported Altay CLI execution context: $properties"
      return 65
    }
    properties=$(jq -er --arg binary /usr/local/bin/altay '
      def value($k): if has($k) then .[$k].data else error("missing property " + $k) end;
      if .type != "a{sv}" or (.data | length) != 1 then error("invalid service properties") else . end |
      .data[0] |
      if any(["RootDirectory", "RootImage", "PAMName", "NetworkNamespacePath"][] as $k |
        value($k); . != "") then error("unsupported root/PAM/network context") else . end |
      if value("DynamicUser") != false or value("PrivateNetwork") != false
      then error("DynamicUser or PrivateNetwork is unsupported") else . end |
      if value("ExecStart") | length != 1 then error("unsupported ExecStart") else . end |
      if any(value("ExecStartEx")[]; .[2] != []) then error("unsupported ExecStart prefixes") else . end |
      if .ExecStart.data[0][0] != $binary or .ExecStart.data[0][1] != [$binary, "serve"]
      then error("unsupported ExecStart") else . end |
      if value("User") == "" or value("User") == "root" or value("User") == "0"
      then error("non-root User required") else . end |
      if value("Group") == "" or (value("WorkingDirectory") | startswith("/") | not)
      then error("explicit Group and absolute WorkingDirectory required") else . end |
      [
        ("User=" + value("User")), ("Group=" + value("Group")),
        ("WorkingDirectory=" + value("WorkingDirectory")),
        ("SupplementaryGroups=" + (value("SupplementaryGroups") | map(@json) | join(" "))),
        ("Environment=" + (value("Environment") | map(@json) | join(" "))),
        ("PassEnvironment=" + (value("PassEnvironment") | map(@json) | join(" "))),
        ("UnsetEnvironment=" + (value("UnsetEnvironment") | map(@json) | join(" "))),
        (value("EnvironmentFiles")[] | "EnvironmentFile=" + (if .[1] then "-" else "" end) + .[0])
      ] |
      if any(.[]; test("[\\n\\r\\u0000]")) then error("unsupported control byte in context") else .[] end
    ' <<< "$json") || {
      msg_error "Cannot reproduce Altay User/Group/WorkingDirectory/environment/ExecStart context"
      return 65
    }
    cli_context=()
    while IFS= read -r record; do cli_context+=("--property=$record"); done <<< "$properties"
    cli_user=$(jq -er '.data[0].User.data' <<< "$json") || return 65
    cli_group=$(jq -er '.data[0].Group.data' <<< "$json") || return 65
    # D-Bus UMask is an integer; systemd's assignment takes octal.
    local mask
    mask=$(jq -er '.data[0].UMask.data | numbers' <<< "$json") || return 65
    printf -v mask '%04o' "$mask"
    cli_context+=("--property=UMask=$mask")
  }

  altay_service_cli() {
    systemd-run --quiet --wait --pipe --collect --expand-environment=no \
      --property=Type=exec --property=NoNewPrivileges=yes \
      --property=RuntimeMaxSec=300 --property=TimeoutStopSec=30 \
      "${cli_context[@]}" -- /usr/local/bin/altay "$@"
  }

  altay_wait_health() {
    local deadline=$((SECONDS + 120))
    until altay_service_cli health > /dev/null 2>&1; do
      if ((SECONDS >= deadline)); then
        msg_error "Altay health failed; recovery remains at $recovery and $backup"
        return 1
      fi
      sleep 1
    done
  }

  altay_validate_operations() {
    local directory ownership
    for directory in /var /var/lib "$operations_root" "$operations"; do
      if [[ "$directory" == "$operations" && ! -e "$directory" && ! -L "$directory" ]]; then break; fi
      if [[ -L "$directory" || ! -d "$directory" ]] ||
        ! ownership=$(stat -c '%u:%a' -- "$directory") ||
        [[ "${ownership%:*}" != 0 ]] || (((8#${ownership#*:} & 022) != 0)); then
        msg_error "Unsafe Altay update state directory: $directory"
        return 252
      fi
    done
    if [[ -e "$restart_marker" || -L "$restart_marker" ]]; then
      if [[ -L "$restart_marker" || ! -f "$restart_marker" ]] ||
        [[ "$(stat -c '%u:%a:%h' -- "$restart_marker")" != 0:600:1 ]]; then
        msg_error "Unsafe Altay restart marker: $restart_marker"
        return 252
      fi
    fi
  }

  altay_record_restart() {
    local temporary
    [[ ! -e "$restart_marker" ]] || return 0
    temporary=$(
      umask 077
      mktemp -- "$operations/.restart-required.XXXXXX"
    ) || return 252
    if ! mv -fT -- "$temporary" "$restart_marker"; then
      rm -f -- "$temporary" || true
      return 252
    fi
  }

  altay_complete_restart() {
    systemctl start altay || return $?
    altay_wait_health || return $?
    systemctl is-active --quiet altay || return $?
    rm -- "$restart_marker" || return 252
  }

  altay_publish_update() {
    local stage="$1" status
    backup=$(mktemp -d /var/backups/altay/pre-update.XXXXXXXX) || return $?
    chown "$cli_user:$cli_group" "$backup" || return $?
    altay_service_cli backup "$backup/home.sqlite" || return $?
    [[ -s "$backup/home.sqlite" ]] || return 252
    install -d -m 0700 -o root -g root "$operations" || return $?
    recovery=$(mktemp -d "$operations/recovery.XXXXXXXX") || return $?
    cp -pL -- /usr/local/bin/altay "$recovery/executable" || return $?
    cmp -s -- /usr/local/bin/altay "$recovery/executable" || return 252
    msg_info "Native backup: $backup/home.sqlite; previous executable: $recovery/executable"
    if [[ "$previous_state" == active ]]; then
      altay_record_restart || return $?
      restart_owed=1
      systemctl stop altay || return $?
    fi
    if _deploy_single_file "$stage/altay" altay /usr/local/bin altay; then
      if [[ "$restart_owed" == 1 ]]; then altay_complete_restart || return $?; fi
    else
      status=$?
      # Never restart after a failed publication unless the live old bytes are
      # positively intact. Never restore a database after attempted activation.
      if [[ "$restart_owed" == 1 ]] && cmp -s -- /usr/local/bin/altay "$recovery/executable"; then
        altay_complete_restart || msg_error "Altay recovery restart failed; retained $recovery and $backup"
      fi
      return "$status"
    fi
  }

  header_info
  check_container_storage
  check_container_resources
  if [[ ! -x /usr/local/bin/altay || ! -f /etc/systemd/system/altay.service || ! -d /var/lib/altay ]]; then
    msg_error "Altay installation not found"
    return 1
  fi
  local HOME=/root stage version status=0 restart_owed=0 force=${UPDATE_FORCE:-0}
  local operations_root=/var/lib/scripts-underground operations restart_marker
  local cli_user cli_group previous_state backup='' recovery=''
  local -a cli_context=()
  operations="$operations_root/altay-update"
  restart_marker="$operations/restart-required"
  altay_validate_operations || return $?
  if [[ -e "$restart_marker" ]]; then
    restart_owed=1
    force=1
  fi
  if UPDATE_FORCE="$force" check_for_gh_release altay alexindigo/altay; then
    previous_state=$(systemctl show --property=ActiveState --value altay) || return $?
    case "$previous_state" in
      active | inactive | failed) ;;
      *)
        msg_error "Altay service state is unsettled: $previous_state"
        return 1
        ;;
    esac
    altay_service_context || return $?
    stage=$(mktemp -d "${TMPDIR:?}/altay.XXXXXX") || return $?
    altay_stage_release "$stage" "$CHECK_UPDATE_RELEASE" version &&
      altay_publish_update "$stage" || status=$?
    rm -rf -- "$stage" || { [[ $status != 0 ]] || status=252; }
    [[ $status == 0 ]] || return "$status"
    printf '%s\n' "$version" > "$HOME/.altay" || return $?
    msg_ok "Updated successfully!"
  else
    status=$?
    [[ "$status" == 1 ]] || return "$status"
  fi
}

# shellcheck source=/dev/null
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "altay" -- "$@"
