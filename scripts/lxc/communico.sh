#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2026 scripts-underground.org
# Author: Alex Indigo (alexindigo)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://github.com/thrudhame/communico

APP="Communico"
var_tags="${var_tags:-chat;communication;matrix}"
var_cpu="${var_cpu:-2}"
var_ram="${var_ram:-2048}"
var_disk="${var_disk:-8}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_unprivileged="${var_unprivileged:-1}"
var_arm64="${var_arm64:-yes}"
var_lxc_tmpdir="${var_lxc_tmpdir:-/var/cache/communico/tmp}"

function install_script() {
  # The bundle transports only the hook body. Keep this verifier in both hooks.
  communico_stage_release() {
    local stage="$1" requested="$2" arch asset raw_tag sums_url digest reported
    local -n selected_version="$3"
    arch=$(get_system_arch dpkg x86_64 arm64) || return $?
    case "$arch" in
      x86_64 | arm64) asset="communico-linux-$arch" ;;
      *)
        msg_error "Unsupported Communico architecture: $arch"
        return 65
        ;;
    esac
    HOME="$stage" FORCE_DEPLOY=1 var_appversion='' USE_ORIGINAL_FILENAME=false \
      fetch_and_deploy_gh_release communico thrudhame/communico singlefile "$requested" "$stage" "$asset" '' "$stage/release.json" || return $?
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
    if ! printf '%s  %s\n' "$digest" "$stage/communico" | sha256sum --check --status; then
      msg_error "Checksum verification failed for $asset ($raw_tag)"
      return 250
    fi
    reported=$("$stage/communico" --version) || return $?
    if [[ "$reported" != "communico $selected_version" ]]; then
      msg_error "Communico executable version does not match release $raw_tag"
      return 250
    fi
  }

  communico_setup_environment() {
    # Older releases reject unknown COMMUNICO_* names before starting setup.
    if dpkg --compare-versions "$1" ge 0.2.0; then
      printf '%s\n' COMMUNICO_SETUP_DEFAULT_ADMIN_BIND=0.0.0.0
    else
      printf '%s\n' COMMUNICO_ADMIN_HTTP_PORT=80
    fi
  }

  local stage requested version service_tmpdir setup_environment status=0
  # The LXC creator passes its version override as APPLICATION_VERSION.
  requested=$(var_appversion="${var_appversion:-${APPLICATION_VERSION:-}}" _app_release_version communico latest) || return $?

  msg_info "Installing Dependencies"
  $STD apt install -y ca-certificates curl openssl
  msg_ok "Installed Dependencies"

  stage=$(mktemp -d "${TMPDIR:?}/communico.XXXXXX") || return $?
  communico_stage_release "$stage" "$requested" version &&
    _deploy_single_file "$stage/communico" communico /usr/local/bin communico || status=$?
  rm -rf -- "$stage" || { [[ $status != 0 ]] || status=252; }
  [[ $status == 0 ]] || return "$status"

  msg_info "Creating Service"
  if ! getent passwd communico > /dev/null; then
    useradd --system --user-group --home-dir /var/lib/communico --shell /usr/sbin/nologin communico
  fi
  service_tmpdir=${var_lxc_tmpdir//\\/\\\\}
  service_tmpdir=${service_tmpdir//\"/\\\"}
  service_tmpdir=${service_tmpdir//%/%%}
  setup_environment=$(communico_setup_environment "$version") || return $?
  cat << EOF > /etc/systemd/system/communico.service
[Unit]
Description=Communico Matrix homeserver
After=network.target

[Service]
User=communico
Group=communico
StateDirectory=communico
StateDirectoryMode=0750
WorkingDirectory=/var/lib/communico
Environment="TMPDIR=$service_tmpdir"
Environment=$setup_environment
ExecStart=/usr/local/bin/communico serve
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=yes
Restart=on-failure
RestartSec=2
TimeoutStopSec=60

[Install]
WantedBy=multi-user.target
EOF
  chmod 0644 /etc/systemd/system/communico.service
  systemctl daemon-reload
  systemctl enable -q --now communico
  printf '%s\n' "$version" > /root/.communico
  msg_ok "Created Service"
}

function post_install_script() {
  msg_ok "Completed successfully!\n"
  echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
  echo -e "${INFO}${YW}Open the Setup Wizard from your trusted network to create Home, pair a Facade, or restore Home:${CL}"
  echo -e "${GATEWAY}${BGN}http://${IP}/${CL}"
  echo -e "${INFO}${YW}For restore, read the recovery code inside the container: journalctl -u communico${CL}"
  echo -e "${INFO}${YW}Restore and recovery-kit operations require HTTPS or an SSH loopback tunnel; see the catalogue guide.${CL}"
  echo -e "${INFO}${YW}After Home setup, configure encrypted backups in Admin > Backups and save the recovery kit off-server.${CL}"
}

function update_script() {
  # The install and update bundles each need their own copy of this verifier.
  communico_stage_release() {
    local stage="$1" requested="$2" arch asset raw_tag sums_url digest reported
    local -n selected_version="$3"
    arch=$(get_system_arch dpkg x86_64 arm64) || return $?
    case "$arch" in
      x86_64 | arm64) asset="communico-linux-$arch" ;;
      *)
        msg_error "Unsupported Communico architecture: $arch"
        return 65
        ;;
    esac
    HOME="$stage" FORCE_DEPLOY=1 var_appversion='' USE_ORIGINAL_FILENAME=false \
      fetch_and_deploy_gh_release communico thrudhame/communico singlefile "$requested" "$stage" "$asset" '' "$stage/release.json" || return $?
    raw_tag=$(jq -er '.tag_name | strings | select(length > 0)' "$stage/release.json") || return 250
    if [[ "$raw_tag" != "$requested" ]]; then
      msg_error "Checked Communico release $requested, but GitHub returned $raw_tag"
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
    if ! printf '%s  %s\n' "$digest" "$stage/communico" | sha256sum --check --status; then
      msg_error "Checksum verification failed for $asset ($raw_tag)"
      return 250
    fi
    reported=$("$stage/communico" --version) || return $?
    if [[ "$reported" != "communico $selected_version" ]]; then
      msg_error "Communico executable version does not match release $raw_tag"
      return 250
    fi
  }

  communico_validate_restart_obligation() {
    local directory ownership
    for directory in /var /var/lib "$operations_root" "${restart_marker%/*}"; do
      if [[ "$directory" == "${restart_marker%/*}" && ! -e "$directory" && ! -L "$directory" ]]; then
        return 0
      fi
      if [[ -L "$directory" || ! -d "$directory" ]] ||
        ! ownership=$(stat -c '%u:%a' -- "$directory") ||
        [[ "${ownership%:*}" != 0 ]] || (((8#${ownership#*:} & 022) != 0)); then
        msg_error "Unsafe Communico update state directory: $directory"
        return 252
      fi
    done
    if [[ -e "$restart_marker" || -L "$restart_marker" ]]; then
      if [[ -L "$restart_marker" || ! -f "$restart_marker" ]] ||
        [[ "$(stat -c '%u:%a:%h' -- "$restart_marker")" != 0:600:1 ]]; then
        msg_error "Unsafe Communico restart marker: $restart_marker"
        return 252
      fi
    fi
  }

  communico_record_restart_obligation() {
    local directory="${restart_marker%/*}" temporary
    if [[ -e "$restart_marker" ]]; then return 0; fi
    if [[ ! -d "$directory" ]]; then
      install -d -m 0700 -o 0 -g 0 -- "$directory" || return 252
    fi
    temporary=$(
      umask 077
      mktemp -- "$directory/.restart-required.XXXXXX"
    ) || return 252
    if ! mv -fT -- "$temporary" "$restart_marker"; then
      rm -f -- "$temporary" || true
      msg_error "Could not record the Communico restart obligation"
      return 252
    fi
  }

  communico_complete_restart() {
    systemctl start communico || return $?
    systemctl is-active --quiet communico || return $?
    rm -- "$restart_marker" || return 252
  }

  communico_publish_update() {
    local stage="$1" previous_state status
    previous_state=$(systemctl show --property=ActiveState --value communico) || return $?
    case "$previous_state" in
      active)
        communico_record_restart_obligation || return $?
        restart_owed=1
        systemctl stop communico || return $?
        ;;
      inactive | failed) ;;
      *)
        msg_error "Communico is in service state '$previous_state'; retry once it settles"
        return 1
        ;;
    esac

    _deploy_single_file "$stage/communico" communico /usr/local/bin communico || {
      status=$?
      if [[ "$restart_owed" == 1 ]]; then
        communico_complete_restart || msg_error "Could not complete the restart of the previous Communico executable"
      fi
      return "$status"
    }
    if [[ "$restart_owed" == 1 ]]; then
      communico_complete_restart || return $?
    fi
  }

  header_info
  check_container_storage
  check_container_resources
  if [[ ! -x /usr/local/bin/communico || ! -f /etc/systemd/system/communico.service || ! -d /var/lib/communico ]]; then
    msg_error "Communico installation not found"
    return 1
  fi

  local HOME=/root stage version status=0 restart_owed=0 force=${UPDATE_FORCE:-0}
  local operations_root=/var/lib/scripts-underground restart_marker
  restart_marker="$operations_root/communico-update/restart-required"
  communico_validate_restart_obligation || return $?
  if [[ -e "$restart_marker" ]]; then
    restart_owed=1
    force=1
  fi
  if UPDATE_FORCE="$force" check_for_gh_release communico thrudhame/communico; then
    stage=$(mktemp -d "${TMPDIR:?}/communico.XXXXXX") || return $?
    communico_stage_release "$stage" "$CHECK_UPDATE_RELEASE" version &&
      communico_publish_update "$stage" || status=$?
    rm -rf -- "$stage" || { [[ $status != 0 ]] || status=252; }
    [[ $status == 0 ]] || return "$status"
    printf '%s\n' "$version" > "$HOME/.communico"
    msg_ok "Updated successfully!"
  else
    status=$?
    [[ "$status" == 1 ]] || return "$status"
  fi
}

# shellcheck source=/dev/null
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "communico" -- "$@"
