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

  altay_require_stopped() {
    local properties key value state='' pid='' states=0 pids=0 status=0
    properties=$(systemctl show --property=ActiveState --property=MainPID altay) || status=$?
    if [[ "$status" == 0 ]]; then
      while IFS='=' read -r key value; do
        case "$key" in
          ActiveState)
            state=$value
            states=$((states + 1))
            ;;
          MainPID)
            pid=$value
            pids=$((pids + 1))
            ;;
        esac
      done <<< "$properties"
      if [[ "$states" == 1 && "$pids" == 1 && "$pid" == 0 &&
        ("$state" == inactive || "$state" == failed) ]]; then return 0; fi
      status=65
    fi
    msg_error "Altay must be stopped before updating. Run: systemctl stop altay; update; systemctl start altay. Inspect systemctl status altay if its stopped state cannot be confirmed."
    return "$status"
  }

  altay_service_context() {
    local json properties record
    record=$(systemctl show --property=NeedDaemonReload --value altay) || return $?
    [[ "$record" == no ]] || {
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
      if any(.[]; explode | any(. == 0 or . == 10 or . == 13))
      then error("unsupported control byte in context") else .[] end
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
    cli_uid=$(id -u "$cli_user") || return 65
    record=$(getent group "$cli_group") || return 65
    IFS=: read -r _ _ cli_gid _ <<< "$record"
    [[ "$cli_uid" =~ ^[1-9][0-9]*$ && "$cli_gid" =~ ^[0-9]+$ ]] || return 65
    # Never expose environment values to the update log.
    (
      umask 077
      systemd-run --quiet --wait --pipe --collect --expand-environment=no \
        --property=Type=exec --property=NoNewPrivileges=yes \
        "${cli_context[@]}" -- /usr/bin/env -0 > "$stage/context.env"
    ) || return $?
    # Freeze the probed environment rather than reading mutable files again for
    # backup. systemd still owns parsing; no TOML or shell-like evaluation.
    local -a frozen=()
    for record in "${cli_context[@]}"; do
      case "$record" in
        --property=Environment=* | --property=EnvironmentFile=* | --property=PassEnvironment=* | --property=UnsetEnvironment=*) ;;
        *) frozen+=("$record") ;;
      esac
    done
    properties=$(jq -eRrsc '
      split("\u0000") |
      if .[-1] != "" then error("incomplete environment") else .[:-1] end |
      map(@json) | join(" ")
    ' "$stage/context.env") || return 65
    cli_context=("${frozen[@]}" "--property=Environment=$properties")
  }

  altay_service_cli() {
    systemd-run --quiet --wait --pipe --collect --expand-environment=no \
      --property=Type=exec --property=NoNewPrivileges=yes \
      --property=TimeoutStopSec=30 \
      "${cli_context[@]}" -- /usr/local/bin/altay "$@"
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
  }

  altay_backup_root() {
    local default_uid metadata
    default_uid=$(id -u altay) || return 65
    backup_root=/var/backups/altay
    [[ "$cli_uid" == "$default_uid" ]] || backup_root="${backup_root}-$cli_uid"
    if [[ ! -e "$backup_root" && ! -L "$backup_root" ]]; then
      mkdir -m 0700 -- "$backup_root" || return $?
      chown "$cli_uid:$cli_gid" "$backup_root" || return $?
    fi
    metadata=$(stat -c '%u:%g:%a' -- "$backup_root") || return 252
    if [[ -L "$backup_root" || ! -d "$backup_root" || "$metadata" != "$cli_uid:$cli_gid:700" ]]; then
      msg_error "Unsafe Altay backup directory (not modified): $backup_root"
      return 252
    fi
  }

  altay_publish_update() {
    local stage="$1"
    # Point-in-time checks do not exclude an independent administrator's start.
    altay_require_stopped || return $?
    altay_backup_root || return $?
    backup=$(mktemp -d "$backup_root/pre-update.XXXXXXXX") || return $?
    chown "$cli_uid:$cli_gid" "$backup" || return $?
    altay_service_cli backup "$backup/home.sqlite" || return $?
    [[ -s "$backup/home.sqlite" ]] || return 252
    install -d -m 0700 -o root -g root "$operations" || return $?
    recovery=$(mktemp -d "$operations/recovery.XXXXXXXX") || return $?
    cp -pL -- /usr/local/bin/altay "$recovery/executable" || return $?
    cmp -s -- /usr/local/bin/altay "$recovery/executable" || return 252
    msg_info "Native backup: $backup/home.sqlite; previous executable: $recovery/executable"
    altay_require_stopped || return $?
    _deploy_single_file "$stage/altay" altay /usr/local/bin altay
  }

  header_info
  check_container_storage
  check_container_resources
  if [[ ! -x /usr/local/bin/altay || ! -f /etc/systemd/system/altay.service || ! -d /var/lib/altay ]]; then
    msg_error "Altay installation not found"
    return 1
  fi
  local HOME=/root stage version status=0
  local operations_root=/var/lib/scripts-underground operations
  local cli_user cli_group cli_uid cli_gid backup_root backup='' recovery=''
  local -a cli_context=()
  operations="$operations_root/altay-update"
  altay_validate_operations || return $?
  if check_for_gh_release altay alexindigo/altay; then
    altay_require_stopped || return $?
    stage=$(mktemp -d "${TMPDIR:?}/altay.XXXXXX") || return $?
    altay_service_context &&
      altay_stage_release "$stage" "$CHECK_UPDATE_RELEASE" version &&
      altay_publish_update "$stage" || status=$?
    rm -rf -- "$stage" || { [[ $status != 0 ]] || status=252; }
    [[ $status == 0 ]] || return "$status"
    printf '%s\n' "$version" > "$HOME/.altay" || return $?
    msg_ok "Updated successfully! Altay is still stopped. Run systemctl start altay, then check native health and journalctl -u altay."
  else
    status=$?
    [[ "$status" == 1 ]] || return "$status"
  fi
}

# shellcheck source=/dev/null
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "altay" -- "$@"
