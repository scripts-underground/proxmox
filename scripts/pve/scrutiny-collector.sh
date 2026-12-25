#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2026 scripts-underground.org
# Author: Alex Indigo (alexindigo)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://github.com/AnalogJ/scrutiny

set -euo pipefail

# shellcheck disable=SC2034  # read by the framework
APP="Scrutiny-Collector"
var_collector_api_endpoint="${var_collector_api_endpoint:-}"
var_collector_host_id="${var_collector_host_id:-}"
COLLECTOR_ROOT="/opt/scrutiny"
COLLECTOR_STATE="/var/lib/scripts-underground/scrutiny-collector"
COLLECTOR_SERVICE="/etc/systemd/system/scrutiny-collector.service"
COLLECTOR_TIMER="/etc/systemd/system/scrutiny-collector.timer"
COLLECTOR_OWNER="scripts-underground/scrutiny-collector"
COLLECTOR_STAGE=""
COLLECTOR_FILE_STAGE=""
COLLECTOR_STATE_STAGE=""
COLLECTOR_CONFIG=""

function collector_error() {
  printf 'Scrutiny collector: %s\n' "$*" >&2
  return 65
}

function collector_cleanup() {
  local status=$? cleanup_status=0 path
  trap - EXIT
  for path in "$COLLECTOR_FILE_STAGE" "$COLLECTOR_STATE_STAGE" "$COLLECTOR_STAGE"; do
    [[ -n "$path" ]] || continue
    rm -rf -- "$path" || {
      cleanup_status=$?
      printf 'Scrutiny collector stage retained: %s\n' "$path" >&2
    }
  done
  if declare -F stop_spinner > /dev/null; then stop_spinner || true; fi
  [[ "$status" != 0 ]] || status=$cleanup_status
  exit "$status"
}

function collector_install_traps() {
  trap collector_cleanup EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
}

function collector_require_pve() {
  [[ "$EUID" == 0 ]] || {
    collector_error 'Run as root on the PVE machine that owns the disks.'
    return $?
  }
  command -v pveversion > /dev/null || {
    collector_error 'Proxmox VE is required.'
    return $?
  }
  pveversion > /dev/null || return $?
}

function collector_load_framework() {
  local file source_status
  # No framework wrapper exists yet. Checked transport is the only pre-lock
  # package work; the app-owned lifecycle never sources a partial response.
  STD=''
  if ! command -v curl > /dev/null; then
    $STD apt update || return $?
    $STD apt install -y curl || return $?
    command -v curl > /dev/null || return 127
  fi
  COLLECTOR_STAGE=$(mktemp -d "${TMPDIR:-/var/tmp}/scrutiny-collector.XXXXXXXX") || return $?
  for file in core.func error_handler.func tools.func; do
    curl -fsSL --connect-timeout 10 --max-time 120 -o "$COLLECTOR_STAGE/$file" "$REPO_BASE/misc/$file" || return $?
    [[ -f "$COLLECTOR_STAGE/$file" && -s "$COLLECTOR_STAGE/$file" && ! -L "$COLLECTOR_STAGE/$file" ]] || return 65
  done
  for file in core.func error_handler.func tools.func; do
    source_status=0
    # shellcheck disable=SC1090
    source "$COLLECTOR_STAGE/$file" || source_status=$?
    # Shared helpers can install traps at source time. This standalone command
    # owns its lifetime even when a helper returns a failure after installing them.
    collector_install_traps
    [[ "$source_status" == 0 ]] || return "$source_status"
  done
  load_functions || return $?
}

function collector_has_marker() {
  local path="$COLLECTOR_STATE/$1" value
  [[ -f "$path" && ! -L "$path" ]] || return 1
  value=$(cat -- "$path") || return $?
  [[ "$value" == "$COLLECTOR_OWNER" ]]
}

function collector_check_paths() {
  local path
  for path in "$COLLECTOR_ROOT" "$COLLECTOR_STATE" "$COLLECTOR_STATE/home"; do
    if [[ -L "$path" || (-e "$path" && ! -d "$path") ]]; then
      collector_error "Expected a directory, not an alias or file: $path"
      return $?
    fi
  done
  for path in "$COLLECTOR_ROOT/scrutiny-collector" "$COLLECTOR_SERVICE" "$COLLECTOR_TIMER" \
    "$COLLECTOR_STATE/.owner" "$COLLECTOR_STATE/.installed" "$COLLECTOR_STATE/home/.scrutiny-collector"; do
    if [[ -L "$path" || (-e "$path" && ! -f "$path") ]]; then
      collector_error "Expected an owned regular file: $path"
      return $?
    fi
  done
  if collector_has_marker .owner; then
    for path in "$COLLECTOR_SERVICE" "$COLLECTOR_TIMER"; do
      if [[ -e "$path" ]]; then
        grep -Fxq -- "# $COLLECTOR_OWNER" "$path" || {
          collector_error "Unit has no collector ownership comment: $path"
          return $?
        }
      fi
    done
  else
    for path in "$COLLECTOR_STATE" "$COLLECTOR_ROOT/scrutiny-collector" "$COLLECTOR_SERVICE" "$COLLECTOR_TIMER"; do
      if [[ -e "$path" ]]; then
        collector_error "Refusing an occupied path without collector ownership: $path"
        return $?
      fi
    done
  fi
}

function collector_select_action() {
  local action="${SCRUTINY_COLLECTOR_ACTION:-}"
  case "$action" in
    '' | update | uninstall | abort) ;;
    *)
      collector_error 'SCRUTINY_COLLECTOR_ACTION must be update, uninstall or abort.'
      return $?
      ;;
  esac
  if [[ "$action" == abort ]]; then
    printf '%s\n' abort
  elif collector_has_marker .owner; then
    if collector_has_marker .installed; then
      if [[ -z "$action" ]]; then
        read -rp 'Already installed: update / uninstall / abort [abort]: ' action || true
        action="${action:-abort}"
      fi
      case "$action" in
        update | uninstall | abort) printf '%s\n' "$action" ;;
        *)
          collector_error 'Choose update, uninstall or abort.'
          return $?
          ;;
      esac
    elif [[ "$action" == uninstall ]]; then
      printf '%s\n' uninstall
    else
      printf '%s\n' install
    fi
  elif [[ -n "$action" ]]; then
    collector_error 'No owned Scrutiny collector installation found.'
    return $?
  else
    printf '%s\n' install
  fi
}

function collector_claim_state() {
  if collector_has_marker .owner; then return 0; fi
  mkdir -p -- "${COLLECTOR_STATE%/*}" || return $?
  COLLECTOR_STATE_STAGE=$(mktemp -d "${COLLECTOR_STATE%/*}/.scrutiny-collector.XXXXXXXX") || return $?
  printf '%s\n' "$COLLECTOR_OWNER" > "$COLLECTOR_STATE_STAGE/.owner" || return $?
  chmod 0600 "$COLLECTOR_STATE_STAGE/.owner" || return $?
  mv -nT -- "$COLLECTOR_STATE_STAGE" "$COLLECTOR_STATE" || return $?
  [[ ! -d "$COLLECTOR_STATE_STAGE" ]] || return 65
  COLLECTOR_STATE_STAGE=''
}

function collector_select_config() {
  local path
  COLLECTOR_CONFIG="$COLLECTOR_ROOT/config/collector.yaml"
  for path in "$COLLECTOR_ROOT/config/collector.yaml" "$COLLECTOR_ROOT/config/collector.yml"; do
    if [[ -e "$path" || -L "$path" ]]; then
      [[ -f "$path" ]] || {
        collector_error "Expected regular native config: $path"
        return $?
      }
      # An existing regular referent is input only; do not change its link,
      # bytes or mode. YAML takes precedence over YML just as upstream does.
      COLLECTOR_CONFIG="$path"
      return 0
    fi
  done
}

function collector_normalize_endpoint() {
  local endpoint=$1 authority port
  # The native consumer resolves relative api/... paths against this base.
  # Query/fragment or an empty authority cannot describe that base.
  if [[ ! "$endpoint" =~ ^https?://[^/?#[:space:]]+(/[^?#[:space:]]*)?$ || "$endpoint" == *[[:cntrl:]]* ]]; then
    collector_error 'Enter an absolute HTTP(S) dashboard endpoint, with an optional base path and no query or fragment.'
    return $?
  fi
  authority=${endpoint#*://}
  authority=${authority%%/*}
  authority=${authority##*@}
  if [[ ! "$authority" =~ ^(\[[[:xdigit:]:.]+\]|[[:alnum:]_][[:alnum:]_.-]*)(:([0-9]{1,5}))?$ ]]; then
    collector_error 'The dashboard endpoint requires a host and an optional numeric port.'
    return $?
  fi
  port=${BASH_REMATCH[3]}
  if [[ -n "$port" ]] && ((10#$port < 1 || 10#$port > 65535)); then
    collector_error 'The dashboard endpoint port must be from 1 to 65535.'
    return $?
  fi
  while [[ "$endpoint" == */ ]]; do endpoint=${endpoint%/}; done
  printf '%s/\n' "$endpoint"
}

function collector_publish_file() {
  local destination=$1 mode=$2
  chmod "$mode" "$COLLECTOR_FILE_STAGE" || return $?
  mv -T -- "$COLLECTOR_FILE_STAGE" "$destination" || return $?
  COLLECTOR_FILE_STAGE=''
}

function collector_prepare_config() {
  local endpoint="$var_collector_api_endpoint" host_id="$var_collector_host_id"
  collector_select_config || return $?
  [[ ! -f "$COLLECTOR_CONFIG" ]] || return 0
  if [[ -z "$endpoint" ]]; then
    read -rp 'Scrutiny dashboard HTTP(S) endpoint (required): ' endpoint || true
  fi
  endpoint=$(collector_normalize_endpoint "$endpoint") || return $?
  if [[ -z "$host_id" ]]; then host_id=$(hostname -s) || return $?; fi
  [[ -n "$host_id" ]] || {
    collector_error 'The collector host label is empty.'
    return $?
  }
  mkdir -p -- "$COLLECTOR_ROOT/config" || return $?
  COLLECTOR_FILE_STAGE=$(mktemp "$COLLECTOR_ROOT/config/.collector.yaml.XXXXXXXX") || return $?
  jq -n --arg endpoint "$endpoint" --arg host_id "$host_id" \
    '{version: 1, host: {id: $host_id}, api: {endpoint: $endpoint}}' > "$COLLECTOR_FILE_STAGE" || return $?
  collector_publish_file "$COLLECTOR_CONFIG" 0600 || return $?
}

function collector_deploy() {
  local version=$1 architecture
  architecture=$(get_system_arch) || return $?
  case "$architecture" in
    amd64 | arm64) ;;
    *)
      collector_error "Unsupported collector architecture: $architecture"
      return $?
      ;;
  esac
  HOME="$COLLECTOR_STATE/home" USE_ORIGINAL_FILENAME=false fetch_and_deploy_gh_release \
    scrutiny-collector AnalogJ/scrutiny singlefile "$version" "$COLLECTOR_ROOT" \
    "scrutiny-collector-metrics-linux-${architecture}" || return $?
}

function collector_prepare_units() {
  if [[ ! -f "$COLLECTOR_SERVICE" ]]; then
    COLLECTOR_FILE_STAGE=$(mktemp "${COLLECTOR_SERVICE%/*}/.scrutiny-collector.service.XXXXXXXX") || return $?
    cat > "$COLLECTOR_FILE_STAGE" << 'EOF' || return $?
# scripts-underground/scrutiny-collector
[Unit]
Description=Scrutiny SMART collector
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
User=root
WorkingDirectory=/opt/scrutiny
Environment=PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
ExecStart=/opt/scrutiny/scrutiny-collector run
EOF
    collector_publish_file "$COLLECTOR_SERVICE" 0644 || return $?
  fi
  if [[ ! -f "$COLLECTOR_TIMER" ]]; then
    COLLECTOR_FILE_STAGE=$(mktemp "${COLLECTOR_TIMER%/*}/.scrutiny-collector.timer.XXXXXXXX") || return $?
    cat > "$COLLECTOR_FILE_STAGE" << 'EOF' || return $?
# scripts-underground/scrutiny-collector
[Unit]
Description=Daily Scrutiny SMART collection

[Timer]
OnCalendar=*-*-* 02:00:00
Persistent=true
RandomizedDelaySec=30
Unit=scrutiny-collector.service

[Install]
WantedBy=timers.target
EOF
    collector_publish_file "$COLLECTOR_TIMER" 0644 || return $?
  fi
}

function collector_mark_installed() {
  COLLECTOR_FILE_STAGE=$(mktemp "$COLLECTOR_STATE/.installed.XXXXXXXX") || return $?
  printf '%s\n' "$COLLECTOR_OWNER" > "$COLLECTOR_FILE_STAGE" || return $?
  collector_publish_file "$COLLECTOR_STATE/.installed" 0600 || return $?
}

function collector_unit_state() {
  local unit=$1 output line load='' active=''
  output=$(systemctl show -p LoadState -p ActiveState "$unit") || return $?
  while IFS= read -r line; do
    case "$line" in
      LoadState=*)
        [[ -z "$load" ]] || return 65
        load=${line#*=}
        ;;
      ActiveState=*)
        [[ -z "$active" ]] || return 65
        active=${line#*=}
        ;;
      *) return 65 ;;
    esac
  done <<< "$output"
  case "$load" in loaded | not-found | stub | bad-setting | error | merged | masked) ;; *) return 65 ;; esac
  case "$active" in active | reloading | inactive | failed | activating | deactivating | maintenance | refreshing) ;; *) return 65 ;; esac
  printf '%s %s\n' "$load" "$active"
}

function collector_stop_unit() {
  local unit=$1 kind=$2 state
  state=$(collector_unit_state "$unit") || return $?
  # Missing inactive units are normal after a partially completed uninstall.
  # A missing but still active unit must still go through checked control.
  case "$state" in
    'not-found inactive' | 'not-found failed') ;;
    *)
      if [[ "$kind" == timer ]]; then
        systemctl disable --now "$unit" || return $?
      else
        systemctl stop "$unit" || return $?
      fi
      ;;
  esac
  state=$(collector_unit_state "$unit") || return $?
  case "$state" in
    *' inactive' | *' failed') return 0 ;;
    *)
      collector_error "Unit has not stopped: $unit ($state)"
      return $?
      ;;
  esac
}

function install_script() {
  local version
  collector_claim_state || return $?
  mkdir -p -- "$COLLECTOR_STATE/home" || return $?
  $STD apt install -y smartmontools jq ca-certificates || return $?
  collector_prepare_config || return $?
  version=$(_app_release_version scrutiny-collector latest) || return $?
  # A pending install is not a version-only update. Force the payload if a
  # prior attempt published a marker but did not finish installation.
  FORCE_DEPLOY=1 collector_deploy "$version" || return $?
  collector_prepare_units || return $?
  systemctl daemon-reload || return $?
  systemctl start scrutiny-collector.service || return $?
  systemctl enable --now scrutiny-collector.timer || return $?
  collector_mark_installed || return $?
}

function post_install_script() {
  printf '%s\n' 'Scrutiny collector process completed; daily timer enabled.'
  printf 'Native configuration: %s\n' "$COLLECTOR_CONFIG"
  printf '%s\n' 'Check the dashboard for device metrics and journalctl -u scrutiny-collector.service for device results.'
  printf '%s\n' 'Process success does not certify metric delivery. Re-run this script to update or uninstall.'
}

function update_script() {
  if HOME="$COLLECTOR_STATE/home" check_for_gh_release scrutiny-collector AnalogJ/scrutiny; then
    collector_deploy "$CHECK_UPDATE_RELEASE" || return $?
    printf '%s\n' 'Collector executable updated; the next activation uses it. Configuration and timer retained.'
  else
    local release_status=$?
    [[ "$release_status" == 1 ]] || return "$release_status"
  fi
}

# Ownership and the state directory must go together: a directory left without
# its marker looks like somebody else's to the next run. Files we did not create
# stay where they are, and then only the marker is removed.
function collector_retire_state() {
  local other
  other=$(find "$COLLECTOR_STATE" -mindepth 1 ! -path "$COLLECTOR_STATE/.owner" -print -quit) || return $?
  if [[ -n "$other" ]]; then
    rm -f -- "$COLLECTOR_STATE/.owner" || return $?
    return 0
  fi
  COLLECTOR_STATE_STAGE=$(mktemp -d "${COLLECTOR_STATE%/*}/.scrutiny-collector.XXXXXXXX") || return $?
  mv -T -- "$COLLECTOR_STATE" "$COLLECTOR_STATE_STAGE" || return $?
  rm -rf -- "$COLLECTOR_STATE_STAGE" || return $?
  COLLECTOR_STATE_STAGE=''
}

function uninstall_script() {
  collector_select_config || return $?
  collector_stop_unit scrutiny-collector.timer timer || return $?
  collector_stop_unit scrutiny-collector.service service || return $?
  rm -f -- "$COLLECTOR_ROOT/scrutiny-collector" "$COLLECTOR_SERVICE" "$COLLECTOR_TIMER" || return $?
  systemctl daemon-reload || return $?
  rm -f -- "$COLLECTOR_STATE/home/.scrutiny-collector" "$COLLECTOR_STATE/.installed" || return $?
  if [[ -d "$COLLECTOR_STATE/home" ]]; then
    rmdir --ignore-fail-on-non-empty -- "$COLLECTOR_STATE/home" || return $?
  fi
  collector_retire_state || return $?
  printf 'Collector uninstalled. Native configuration retained: %s\n' "$COLLECTOR_CONFIG"
}

function collector_main() {
  local action
  collector_require_pve || return $?
  # Reject invalid/abort requests before even bootstrap transport effects.
  case "${SCRUTINY_COLLECTOR_ACTION:-}" in
    '' | update | uninstall) ;;
    abort)
      printf 'Aborted.\n'
      return 0
      ;;
    *)
      collector_error 'SCRUTINY_COLLECTOR_ACTION must be update, uninstall or abort.'
      return $?
      ;;
  esac
  collector_install_traps
  collector_load_framework || return $?
  app_maintenance_begin scrutiny-collector || return $?
  collector_check_paths || return $?
  action=$(collector_select_action) || return $?
  case "$action" in
    install)
      install_script || return $?
      post_install_script
      ;;
    update) update_script ;;
    uninstall) uninstall_script ;;
    abort) printf 'Aborted.\n' ;;
  esac
}

collector_main "$@"
