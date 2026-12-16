#!/usr/bin/env bash
# Use the real cold bundle, release publisher and pending owner. Model GitHub,
# the released archive contents, account creation and the systemd boundary.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/addon-release.sh"

app=unpackerr
script_type=lxc
release_mode=prebuild
variants=(fresh fresh-arm64 fresh-download selected selected-arm64 no-update checker download
  publication restart force missing-binary missing-config missing-unit missing-state)
hook_paths=(/var/lib/unpackerr unpackerr-state)

runtime_hooks_variant() {
  case "$variant" in
    fresh-arm64) role=install ;;
    fresh-download) role=install fault=download ;;
    checker | publication | restart) fault=$variant ;;
  esac
}

runtime_hooks_expected() {
  case "$variant" in
    checker) expected=17 ;;
    publication) expected=54 ;;
    restart) expected=53 ;;
    missing-*) expected=1 ;;
  esac
}

runtime_hooks_model() {
  addon_release_model
  release_asset="unpackerr_2.0.0_linux_$(cat "$c/architecture").tar.gz"
  if [[ "$APP_FAULT" == none && -s "$c/retry-needed" ]]; then
    : > "$c/requests"
    : > "$c/downloads"
    : > "$c/order"
    : > "$c/retry-needed"
  fi
  dpkg() {
    if [[ "$*" == --print-architecture ]]; then cat "$c/architecture"; else command dpkg "$@"; fi
  }
  id() {
    if [[ "$*" == '-u unpackerr' ]]; then
      [[ -s "$c/account" ]] || return 1
      printf '105\n'
    else
      command id "$@"
    fi
  }
  useradd() { printf '%s\n' "$*" > "$c/account"; }
  install() {
    local -a args=("$@")
    local i
    for ((i = 1; i < $#; i++)); do
      if [[ ${args[i]} == unpackerr && ${args[i - 1]} =~ ^-(o|g)$ ]]; then args[i]=105; fi
    done
    command install "${args[@]}"
  }
  curl_download() {
    printf 'download\n' >> "$c/order"
    if [[ "$APP_FAULT" == download ]]; then
      printf '%s\n' "$2" >> "$c/downloads"
      printf 'retry\n' > "$c/retry-needed"
      return 22
    fi
    addon_release_download "$@"
  }
  mv() {
    if [[ "$APP_FAULT" == publication && "$#" == 4 && "$3" == /opt/unpackerr/.gh-binary.*/new &&
      "$4" == /opt/unpackerr/unpackerr ]]; then
      printf 'retry\n' > "$c/retry-needed"
      return 54
    fi
    command mv "$@"
  }
  systemctl() {
    printf '%s\n' "$1" >> "$c/order"
    printf '%s\n' "$*" >> "$c/service-attempts"
    if [[ "$APP_FAULT" == restart ]]; then
      printf 'retry\n' > "$c/retry-needed"
      return 53
    fi
    printf '%s\n' "$*" >> "$c/services"
    printf '%s %s\n' "$(/opt/unpackerr/unpackerr)" "$(< "$HOME/.unpackerr")" > "$c/active-release"
    printf 'unpackerr-service-model\n'
  }
}

runtime_hooks_setup() {
  local arch=amd64
  [[ "$variant" != *arm64 ]] || arch=arm64
  printf '%s\n' "$arch" > "$c/architecture"
  touch "$c/"{requests,downloads,order,service-attempts,retry-needed}
  printf '#!/bin/sh\nprintf "new-unpackerr\\n"\n' > "$c/payload/unpackerr"
  [[ "$role" == update ]] || return 0

  local config=$c/etc/unpackerr unit=$c/etc/systemd/system/unpackerr.service state=$c/unpackerr-state
  mkdir -p "$config" "$unit.d" "$state/custom-inbox" "$state/custom-output"
  printf '[folder.operator]\npath = "%s/custom-inbox"\nextract_path = "%s/custom-output"\n' \
    "$state" "$state" > "$config/unpackerr.conf"
  printf 'existing unit\n' > "$unit"
  printf '[Service]\nRestartSec=2s\n' > "$unit.d/operator.conf"
  printf 'prior archive fixture\n' > "$state/custom-inbox/held.zip"
  printf 'existing extracted bytes\n' > "$state/custom-output/held.txt"
  printf 'existing log\n' > "$state/unpackerr.log"
  printf 'existing history\n' > "$state/unpackerr.history.jsonl"
  chmod 0640 "$config/unpackerr.conf"
  printf '#!/bin/sh\nprintf "old-unpackerr\\n"\n' > "$c/opt/unpackerr/unpackerr"
  chmod 0755 "$c/opt/unpackerr/unpackerr"
  stat -c '%u:%g:%a:%i' "$c/opt/unpackerr/unpackerr" > "$c/old-code"
  local installed=1.0.0
  case "$variant" in
    no-update | force) installed=2.0.0 ;;
    missing-binary) mv "$c/opt/unpackerr/unpackerr" "$c/absent-binary" ;;
    missing-config) mv "$config/unpackerr.conf" "$c/absent-config" ;;
    missing-unit) mv "$unit" "$c/absent-unit" ;;
    missing-state) mv "$state" "$c/absent-state" ;;
  esac
  printf '%s\n' "$installed" > "$c/home/.unpackerr"
  if [[ "$variant" == force ]]; then printf 'interrupted update\n' > "$c/state/unpackerr"; fi
  unpackerr_saved_state > "$c/saved-state"
}

unpackerr_saved_state() {
  local path
  for path in "$c/etc/unpackerr/unpackerr.conf" "$c/etc/systemd/system/unpackerr.service" \
    "$c/etc/systemd/system/unpackerr.service.d/operator.conf" "$c/unpackerr-state/"{custom-inbox/held.zip,custom-output/held.txt,unpackerr.log,unpackerr.history.jsonl}; do
    if [[ -f "$path" ]]; then
      stat -c '%a %u:%g %i' "$path"
      sha256sum "$path"
    else
      printf 'absent %s\n' "$path"
    fi
  done
}

unpackerr_assert_selection() {
  local arch
  arch=$(< "$c/architecture")
  check "$(grep -c '/releases/latest$' "$c/requests" || true)" 1 'queries latest just once'
  if [[ "$role" == update ]]; then
    check "$(grep -c '/releases/tags/v2.0.0$' "$c/requests" || true)" 1 'deploys the exact selected tag'
  fi
  check "$(cat "$c/downloads")" "https://fixture.invalid/v2.0.0/unpackerr_2.0.0_linux_${arch}.tar.gz" \
    'downloads the selected architecture archive'
}

unpackerr_assert_service() {
  check "$(cat "$c/services")" "$1 unpackerr.service" 'only the Unpackerr service is activated'
  check "$(cat "$c/order")" "$2" 'activation follows release publication'
  check "$(cat "$c/active-release")" 'new-unpackerr 2.0.0' 'activation consumes the published binary and marker'
}

unpackerr_assert_install() {
  local config=$c/etc/unpackerr/unpackerr.conf state=$c/unpackerr-state
  local unit=$c/etc/systemd/system/unpackerr.service property log other_log
  check "$(cat "$c/account")" "--system --user-group --home-dir $state --shell /usr/sbin/nologin unpackerr" \
    'creates a non-login account'
  check "$(stat -c '%u:%g:%a' "$state" "$state/tmp" "$state/watch" "$state/extracted" \
    "$c/etc/unpackerr" "$config" "$c/opt/unpackerr" "$c/opt/unpackerr/unpackerr")" \
    $'105:105:750\n105:105:750\n105:105:750\n105:105:750\n0:105:750\n0:105:640\n0:0:755\n0:0:755' \
    'account can access the private state and read root-managed configuration; code stays root-owned'
  check "$(
    python3 - "$config" "$state" << 'PY'
import sys
import tomllib

with open(sys.argv[1], "rb") as handle:
    config = tomllib.load(handle)
state = sys.argv[2]
assert config.pop("webserver") == {"listen_addr": "", "metrics": False}
assert config.pop("folder") == {"default": {
    "path": state + "/watch", "extract_path": state + "/extracted",
    "interval": "0s", "delete_after": "0s", "delete_files": False,
    "delete_original": False, "move_back": False,
}}
assert config == {
    "quiet": False, "parallel": 1, "file_mode": "0644", "dir_mode": "0755",
    "interval": "2m", "start_delay": "1m", "log_file": state + "/unpackerr.log",
    "log_file_mode": "0600", "keep_history": 400,
}
print("preset")
PY
  )" preset 'native TOML sets the watched folder, output and preservation without HTTP'
  for property in Type=simple User=unpackerr Group=unpackerr "WorkingDirectory=$state" \
    "Environment=TMPDIR=$state/tmp" "ExecStart=/opt/unpackerr/unpackerr --config $config" \
    Restart=on-failure RestartSec=5s; do
    check "$(grep -Fx "$property" "$unit" || true)" "$property" "unit sets $property"
  done
  if [[ "$mode" == yes ]]; then
    log=$c/output other_log=$c/build.log
  else
    log=$c/build.log other_log=$c/output
  fi
  check "$(grep -Fo unpackerr-service-model "$log" | wc -l || true)" 1 'service output follows STD mode'
  check "$(grep -Fo unpackerr-service-model "$other_log" | wc -l || true)" 0 'service output is emitted only once'
  unpackerr_assert_selection
  unpackerr_assert_service 'enable -q --now' $'download\nenable'
}

runtime_hooks_assert() {
  if [[ "$role" == install ]]; then
    if [[ "$variant" == fresh-download ]]; then
      unpackerr_assert_selection
      check "$(cat "$c/order")" download 'fresh failed download never starts the service'
      check "$(test ! -e "$c/opt/unpackerr/unpackerr" && test ! -e "$c/etc/unpackerr/unpackerr.conf" &&
        test ! -e "$c/etc/systemd/system/unpackerr.service" && printf absent)" absent 'failed install leaves no binary, config or unit'
    else
      unpackerr_assert_install
    fi
    return
  fi
  check "$(unpackerr_saved_state)" "$(cat "$c/saved-state")" 'preserves settings, unit, drop-in, archive, output, logs and history'
  case "$variant" in
    no-update | checker | missing-*)
      check "$(cat "$c/order")" '' 'no-update or refusal does not download or touch the service'
      if [[ "$variant" == missing-* ]]; then
        check "$(cat "$c/requests")" '' 'missing installation refuses before lookup'
      fi
      ;;
    selected* | force)
      unpackerr_assert_selection
      unpackerr_assert_service restart $'download\nrestart'
      ;;
    download | publication)
      unpackerr_assert_selection
      check "$(cat "$c/order")" download 'failed deployment never touches the service'
      check "$("$c/opt/unpackerr/unpackerr")" old-unpackerr 'failed deployment retains executable bytes'
      check "$(stat -c '%u:%g:%a:%i' "$c/opt/unpackerr/unpackerr")" "$(cat "$c/old-code")" \
        'failed deployment retains executable identity and mode'
      check "$(cat "$c/home/.unpackerr")" 1.0.0 'failed deployment retains the version marker'
      ;;
    restart)
      unpackerr_assert_selection
      check "$(cat "$c/order")" $'download\nrestart' 'failed restart is attempted once after publication'
      check "$(cat "$c/service-attempts")" 'restart unpackerr.service' 'restart targets only Unpackerr'
      check "$("$c/opt/unpackerr/unpackerr") $(cat "$c/home/.unpackerr")" 'new-unpackerr 2.0.0' \
        'failed restart keeps the published release for pending retry'
      check "$(grep -Fc 'Updated Unpackerr' "$c/output" || true)" 0 'failed restart does not claim success'
      ;;
  esac
}

runtime_hooks_retry_needed() { [[ "$role" == update && -s "$c/retry-needed" ]]; }

runtime_hooks_retry_assert() {
  unpackerr_assert_selection
  unpackerr_assert_service restart $'download\nrestart'
  check "$(unpackerr_saved_state)" "$(cat "$c/saved-state")" 'ordinary pending retry preserves operator state'
}

runtime_hooks_main "$@"
