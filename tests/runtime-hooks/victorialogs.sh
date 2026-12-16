#!/usr/bin/env bash
# The generated hooks use the actual release, archive and pending owners.
# HTTP, archive contents, account creation and systemd are external models.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/harness.sh"

app=victorialogs
script_type=lxc
variants=(fresh fresh-pin-arm64 fresh-checker fresh-server-download selected selected-pin-arm64
  no-update checker utility-download server-download publication restart force
  missing-binary missing-env missing-unit)
hook_paths=(/var/lib/victorialogs victorialogs-state)

runtime_hooks_variant() {
  case "$variant" in
    fresh-pin-arm64) role=install ;;
    fresh-checker) role=install fault=checker ;;
    fresh-server-download) role=install fault=server-download ;;
    checker | utility-download | server-download | publication | restart) fault=$variant ;;
  esac
}

runtime_hooks_expected() {
  case "$variant" in
    fresh-checker | checker) expected=17 ;;
    fresh-server-download | utility-download | server-download) expected=250 ;;
    publication) expected=54 ;;
    restart) expected=53 ;;
    missing-*) expected=1 ;;
  esac
}

victorialogs_release_http() {
  [[ "$APP_FAULT" != checker ]] || return 17
  local out='' format='' url='' tag asset arch flavor
  local -a assets=()
  while (($#)); do
    case "$1" in
      -o)
        out=$2
        shift
        ;;
      -w)
        format=$2
        shift
        ;;
      https:*) url=$1 ;;
    esac
    shift
  done
  printf '%s\n' "$url" >> "$c/requests"
  case "$url" in
    */VictoriaMetrics/VictoriaLogs/releases/latest)
      tag=v2.0.0
      [[ $(grep -c '/releases/latest$' "$c/requests") == 1 ]] || tag=v9.0.0
      ;;
    */VictoriaMetrics/VictoriaLogs/releases/tags/*) tag=${url##*/} ;;
    *) return 65 ;;
  esac
  for arch in amd64 arm64; do
    for flavor in victoria-logs vlutils; do
      assets+=("${flavor}-linux-${arch}-${tag}-enterprise.tar.gz" "${flavor}-linux-${arch}-${tag}.tar.gz")
    done
  done
  jq -n --arg tag "$tag" --args \
    '{tag_name:$tag,assets:[$ARGS.positional[] | {name:.,browser_download_url:("https://fixture.invalid/" + $tag + "/" + .)}]}' \
    "${assets[@]}" > "$out"
  [[ -z "$format" ]] || printf 200
}

runtime_hooks_model() {
  if [[ "$APP_FAULT" == none && -s "$c/retry-needed" ]]; then
    : > "$c/requests"
    : > "$c/downloads"
    : > "$c/order"
    : > "$c/retry-needed"
  fi
  curl() { victorialogs_release_http "$@"; }
  curl_download() {
    local asset=${2##*/} payload
    printf '%s\n' "$2" >> "$c/downloads"
    case "$asset" in
      *-enterprise.tar.gz) return 65 ;;
      vlutils-*) payload=utility ;;
      victoria-logs-*) payload=server ;;
      *) return 65 ;;
    esac
    printf '%s\n' "$payload" >> "$c/order"
    if [[ "$APP_FAULT" == "$payload-download" ]]; then
      printf 'pending retry\n' > "$c/retry-needed"
      return 22
    fi
    tar -czf "$1" -C "$c/payload/$payload" .
  }
  dpkg() {
    if [[ "$*" == --print-architecture ]]; then
      cat "$c/architecture"
    else
      command dpkg "$@"
    fi
  }
  mv() {
    if [[ "$APP_FAULT" == publication && "$#" == 4 && "$3" == /opt/victorialogs/.gh-binary.*/new &&
      "$4" == /opt/victorialogs/victoria-logs-prod ]]; then
      printf 'pending retry\n' > "$c/retry-needed"
      printf '%s\n' "$4" > "$c/blocked-rename"
      return 54
    fi
    command mv "$@"
  }
  systemctl() {
    printf '%s\n' "$1" >> "$c/order"
    printf '%s\n' "$*" >> "$c/service-attempts"
    if [[ "$APP_FAULT" == restart ]]; then
      printf 'pending retry\n' > "$c/retry-needed"
      return 53
    fi
    printf '%s\n' "$*" >> "$c/services"
    printf '%s %s %s %s %s\n' "$(/opt/vlutils/vlagent-prod)" "$(/opt/vlutils/vlogscli-prod)" \
      "$(/opt/victorialogs/victoria-logs-prod)" "$(< "$HOME/.vlutils")" "$(< "$HOME/.victorialogs")" >> "$c/active-release"
  }
  id() {
    if [[ "$*" == '-u victorialogs' ]]; then
      [[ -s "$c/account" ]] || return 1
      printf '105\n'
    else
      command id "$@"
    fi
  }
  useradd() { printf '%s\n' "$*" > "$c/account"; }
  install() {
    if [[ "$*" == *'-o victorialogs -g victorialogs'* ]]; then
      printf '%s\n' "$*" > "$c/state-install"
      command install -d -m 0750 -o 105 -g 105 "$c/victorialogs-state" "$c/victorialogs-state/tmp"
    else
      command install "$@"
    fi
  }
}

runtime_hooks_setup() {
  local arch=amd64 selected=v2.0.0 program
  case "$variant" in
    *-pin-arm64)
      arch=arm64 selected=v1.5.0
      printf 'var_lxc_release=%s\n' "$selected" > "$c/context.sh"
      ;;
  esac
  printf '%s\n' "$arch" > "$c/architecture"
  printf '%s\n' "$selected" > "$c/selected"
  touch "$c/"{requests,downloads,order,service-attempts,active-release,retry-needed}
  mkdir -p "$c/payload/"{utility,server}
  for program in utility/vlagent-prod utility/vlogscli-prod server/victoria-logs-prod; do
    printf '#!/bin/sh\nprintf "new-%s\\n"\n' "${program##*/}" > "$c/payload/$program"
    chmod 0755 "$c/payload/$program"
  done
  [[ "$role" == update ]] || return 0

  mkdir -p "$c/etc/victorialogs" "$c/victorialogs-state/tmp" "$c/etc/systemd/system/victorialogs.service.d" "$c/opt/vlutils"
  printf '%s\n' VL_httpListenAddr=:8080 VL_syslog_listenAddr_tcp=:2514 \
    VL_syslog_listenAddr_udp=:3514 VL_retentionPeriod=30d > "$c/etc/victorialogs/victorialogs.env"
  printf 'existing unit\n' > "$c/etc/systemd/system/victorialogs.service"
  printf '[Service]\nRestartSec=2s\n' > "$c/etc/systemd/system/victorialogs.service.d/operator.conf"
  printf 'existing log data\n' > "$c/victorialogs-state/part"
  chmod 0640 "$c/etc/victorialogs/victorialogs.env"
  chmod 0600 "$c/etc/systemd/system/victorialogs.service.d/operator.conf" "$c/victorialogs-state/part"
  printf '#!/bin/sh\nprintf "old-server\\n"\n' > "$c/opt/victorialogs/victoria-logs-prod"
  chmod 0755 "$c/opt/victorialogs/victoria-logs-prod"
  printf 'old utilities\n' > "$c/opt/vlutils/obsolete"
  stat -c '%u:%g:%a:%i' "$c/opt/victorialogs/victoria-logs-prod" > "$c/old-binary"
  local installed=1.0.0
  case "$variant" in
    no-update | force) installed=2.0.0 ;;
    missing-binary) rm "$c/opt/victorialogs/victoria-logs-prod" ;;
    missing-env) rm "$c/etc/victorialogs/victorialogs.env" ;;
    missing-unit) rm "$c/etc/systemd/system/victorialogs.service" ;;
  esac
  printf '%s\n' "$installed" > "$c/home/.victorialogs"
  printf '%s\n' "$installed" > "$c/home/.vlutils"
  if [[ "$variant" == force ]]; then printf 'interrupted same-version update\n' > "$c/state/victorialogs"; fi
  victorialogs_saved_state > "$c/saved-state"
}

victorialogs_saved_state() {
  local path
  for path in "$c/etc/victorialogs/victorialogs.env" "$c/etc/systemd/system/victorialogs.service" \
    "$c/etc/systemd/system/victorialogs.service.d/operator.conf" "$c/victorialogs-state/part"; do
    if [[ -e "$path" ]]; then
      stat -c '%a %u:%g %i' "$path"
      sha256sum "$path"
    else
      printf 'absent %s\n' "$path"
    fi
  done
}

victorialogs_assert_selection() {
  local expected_latest=1 tag arch downloads
  tag=$(< "$c/selected")
  arch=$(< "$c/architecture")
  [[ "$variant" != *-pin-arm64 ]] || expected_latest=0
  check "$(grep -c '/releases/latest$' "$c/requests" || true)" "$expected_latest" 'resolves at most one latest tag'
  downloads="https://fixture.invalid/$tag/vlutils-linux-$arch-$tag.tar.gz"
  if [[ "$1" == both ]]; then downloads+=$'\n'"https://fixture.invalid/$tag/victoria-logs-linux-$arch-$tag.tar.gz"; fi
  check "$(cat "$c/downloads")" "$downloads" 'requests exact selected non-enterprise archives for the architecture, utilities first'
}

victorialogs_assert_deployed() {
  local tag
  tag=$(< "$c/selected")
  check "$("$c/opt/victorialogs/victoria-logs-prod")" new-victoria-logs-prod 'published server runs'
  check "$("$c/opt/vlutils/vlagent-prod")" new-vlagent-prod 'published agent runs'
  check "$("$c/opt/vlutils/vlogscli-prod")" new-vlogscli-prod 'published query tool runs'
  check "$(cat "$c/home/.victorialogs") $(cat "$c/home/.vlutils")" "${tag#v} ${tag#v}" 'both version markers match the selected tag'
  check "$(test ! -e "$c/opt/vlutils/obsolete" && printf yes)" yes 'clean utility publication removes obsolete code'
  victorialogs_assert_selection both
}

victorialogs_assert_service() {
  local tag
  tag=$(< "$c/selected")
  check "$(cat "$c/services")" "$1" 'only the VictoriaLogs service is activated'
  check "$(cat "$c/order")" $'utility\nserver\n'"$2" 'activation follows both required archives'
  check "$(cat "$c/active-release")" "new-vlagent-prod new-vlogscli-prod new-victoria-logs-prod ${tag#v} ${tag#v}" \
    'service activation consumes the published server and utilities'
}

victorialogs_assert_install_settings() {
  local config=$c/etc/victorialogs/victorialogs.env unit=$c/etc/systemd/system/victorialogs.service
  local state=$c/victorialogs-state property
  check "$(cat "$c/account")" "--system --user-group --home-dir $state --shell /usr/sbin/nologin victorialogs" 'uses a non-login system account'
  check "$(stat -c '%u:%g:%a' "$state" "$state/tmp")" $'105:105:750\n105:105:750' 'persistent state and scratch belong to the service account'
  check "$(stat -c '%u:%g:%a' "$c/etc/victorialogs" "$config" "$c/opt/victorialogs")" \
    $'0:0:750\n0:0:640\n0:0:755' 'configuration is private and code is root-owned'
  for property in "VL_storageDataPath=$state" VL_httpListenAddr=:80 VL_syslog_listenAddr_tcp=:514 \
    VL_syslog_listenAddr_udp=:514 VL_retentionPeriod=7d "TMPDIR=$state/tmp"; do
    check "$(grep -Fx "$property" "$config" || true)" "$property" "fresh configuration sets $property"
  done
  for property in User=victorialogs Group=victorialogs "WorkingDirectory=$state" "EnvironmentFile=$config" \
    'ExecStart=/opt/victorialogs/victoria-logs-prod -envflag.enable -envflag.prefix=VL_' \
    AmbientCapabilities=CAP_NET_BIND_SERVICE CapabilityBoundingSet=CAP_NET_BIND_SERVICE Restart=on-failure RestartSec=5s; do
    check "$(grep -Fx "$property" "$unit" || true)" "$property" "fresh unit sets $property"
  done
}

victorialogs_assert_old_server() {
  check "$("$c/opt/victorialogs/victoria-logs-prod")" old-server 'failure retains executable bytes'
  check "$(stat -c '%u:%g:%a:%i' "$c/opt/victorialogs/victoria-logs-prod")" \
    "$(cat "$c/old-binary")" 'failure retains executable inode and metadata'
  check "$(cat "$c/home/.victorialogs")" 1.0.0 'failure retains the old server marker'
  check "$(cat "$c/service-attempts")" '' 'failure before activation never stops or restarts the server'
}

runtime_hooks_assert() {
  if [[ "$role" == install ]]; then
    case "$variant" in
      fresh-checker)
        check "$(cat "$c/order")" '' 'fresh lookup error performs no deployment or activation'
        check "$(test ! -e "$c/account" && printf yes)" yes 'fresh lookup error provisions no account'
        ;;
      fresh-server-download)
        victorialogs_assert_selection both
        check "$(cat "$c/order")" $'utility\nserver' 'fresh server failure leaves service untouched'
        check "$(test ! -e "$c/etc/systemd/system/victorialogs.service" && printf yes)" yes 'fresh server failure does not publish a unit'
        ;;
      *)
        victorialogs_assert_install_settings
        victorialogs_assert_deployed
        victorialogs_assert_service 'enable -q --now victorialogs' enable
        ;;
    esac
    return
  fi
  check "$(victorialogs_saved_state)" "$(cat "$c/saved-state")" 'update preserves operator config, unit, drop-in and data bytes and metadata'
  case "$variant" in
    no-update | checker | missing-*)
      check "$(cat "$c/order")" '' 'no-update or refusal does not download or touch the service'
      if [[ "$variant" == missing-* ]]; then
        check "$(cat "$c/requests")" '' 'missing installation refuses before the release lookup'
      fi
      ;;
    selected* | force)
      victorialogs_assert_deployed
      victorialogs_assert_service 'restart victorialogs' restart
      ;;
    utility-download)
      victorialogs_assert_selection utils
      victorialogs_assert_old_server
      check "$(cat "$c/opt/vlutils/obsolete")" 'old utilities' 'utility download failure retains existing utility code'
      ;;
    server-download | publication)
      victorialogs_assert_selection both
      victorialogs_assert_old_server
      check "$("$c/opt/vlutils/vlagent-prod")" new-vlagent-prod 'utilities may already be published before server failure'
      if [[ "$variant" == publication ]]; then
        check "$(cat "$c/blocked-rename")" /opt/victorialogs/victoria-logs-prod 'injects failure at final executable rename'
      fi
      ;;
    restart)
      victorialogs_assert_deployed
      check "$(cat "$c/service-attempts")" 'restart victorialogs' 'failed restart follows code publication'
      check "$(grep -Fc 'Updated VictoriaLogs' "$c/output" || true)" 0 'failed restart does not claim success'
      ;;
  esac
}

runtime_hooks_retry_needed() {
  [[ "$role" == update && -s "$c/retry-needed" ]]
}

runtime_hooks_retry_assert() {
  victorialogs_assert_deployed
  [[ "$variant" != restart ]] || check "$(cat "$c/service-attempts")" $'restart victorialogs\nrestart victorialogs' \
    'ordinary pending retry makes one new activation attempt'
  victorialogs_assert_service 'restart victorialogs' restart
  check "$(victorialogs_saved_state)" "$(cat "$c/saved-state")" 'cold pending retry preserves operator state'
}

runtime_hooks_main "$@"
