#!/usr/bin/env bash
# Cold bundles use real release selection, publication and pending ownership.
# HTTP responses, package/account setup and the service manager are modeled.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/harness.sh"

app=communico
script_type=lxc
variants=(fresh fresh-arm64 fresh-pin fresh-invalid unsupported selected no-update force checker download
  sums-download missing-sums missing-entry duplicate-entry malformed-entry mismatch version
  publication stopped start start-same missing-binary missing-unit missing-state)
hook_paths=(/var/lib/communico app-state /usr/local/bin/communico local/bin/communico)

runtime_hooks_variant() {
  case "$variant" in
    fresh-arm64 | fresh-pin | fresh-invalid | unsupported) role=install ;;
  esac
  case "$variant" in
    fresh-invalid) fault=mismatch ;;
    start-same) fault=start ;;
    checker | sums-download | missing-sums | missing-entry | duplicate-entry | malformed-entry | mismatch | version | publication | start) fault=$variant ;;
  esac
}

runtime_hooks_expected() {
  case "$variant" in
    unsupported) expected=65 ;;
    checker) expected=17 ;;
    sums-download) expected=22 ;;
    fresh-invalid | missing-sums | missing-entry | duplicate-entry | malformed-entry | mismatch | version) expected=250 ;;
    publication) expected=252 ;;
    start | start-same) expected=53 ;;
    missing-*) expected=1 ;;
  esac
}

communico_release_http() {
  [[ "$APP_FAULT" != checker ]] || return 17
  local output='' format='' url='' tag=v2.0.0 base
  while (($#)); do
    case "$1" in
      -o)
        output=$2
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
    */releases/latest)
      # Within one transaction a second "latest" would select a different tag.
      [[ $(grep -c '/releases/latest$' "$c/requests") == 1 ]] || tag=v9.0.0
      ;;
    */releases/tags/*) tag=${url##*/} ;;
    *) return 22 ;;
  esac
  base="https://fixture.invalid/$tag"
  jq -n --arg tag "$tag" --arg base "$base" --arg fault "$APP_FAULT" '
    {tag_name: $tag, assets: (["communico-linux-x86_64", "communico-linux-arm64"] +
      (if $fault == "missing-sums" then [] else ["SHA256SUMS"] end) |
      map({name: ., browser_download_url: ($base + "/" + .)}))}
  ' > "${output:-/dev/stdout}"
  [[ -z "$format" ]] || printf 200
}

communico_download() {
  local destination=$1 url=$2 name=${2##*/} hash
  printf '%s\n' "$url" >> "$c/downloads"
  case "$name" in
    communico-linux-*)
      printf 'binary\n' >> "$c/order"
      [[ "$APP_FAULT" != download ]] || return 22
      command cp "$c/payload/consumer" "$destination"
      ;;
    SHA256SUMS)
      printf 'checksums\n' >> "$c/order"
      [[ "$APP_FAULT" != sums-download ]] || return 22
      hash=$(sha256sum "$c/payload/consumer")
      hash=${hash%% *}
      if [[ "$APP_FAULT" == mismatch ]]; then
        printf -v hash '%064d' 0
      fi
      case "$APP_FAULT" in
        missing-entry) printf '%s  unrelated\n' "$hash" ;;
        duplicate-entry) printf '%s  %s\n%s *%s\n' "$hash" "$asset" "$hash" "$asset" ;;
        malformed-entry) printf 'not-a-hash  %s\n' "$asset" ;;
        *) printf '%s  unrelated\n%s *%s\n' "$hash" "$hash" "$asset" ;;
      esac > "$destination"
      ;;
    *) return 22 ;;
  esac
}

runtime_hooks_model() {
  local model_arch
  model_arch=$(cat "$c/architecture")
  asset=communico-linux-x86_64
  [[ "$model_arch" != arm64 ]] || asset=communico-linux-arm64
  if [[ -s "$c/install-pin" ]]; then
    # lxc-attach receives the creator's APPLICATION_VERSION export.
    export APPLICATION_VERSION
    APPLICATION_VERSION=$(cat "$c/install-pin")
  fi
  if [[ "${APP_FAULT}" == none && -f "$c/failed-start" ]]; then
    command mv "$c/requests" "$c/failed-requests"
    : > "$c/requests"
    : > "$c/order"
  fi
  curl() { communico_release_http "$@"; }
  curl_download() { communico_download "$@"; }
  dpkg() {
    if [[ "$*" == --print-architecture ]]; then cat "$c/architecture"; else command dpkg "$@"; fi
  }
  apt() { printf '%s\n' "$*" > "$c/packages"; }
  getent() {
    case "$*" in
      'hosts api.github.com') return 0 ;;
      'passwd communico') [[ -s "$c/account" ]] ;;
      *) command getent "$@" ;;
    esac
  }
  useradd() { printf '%s\n' "$*" > "$c/account"; }
  mv() {
    if [[ "$#" == 4 && "$3" == /usr/local/bin/.asset-file.* && "$4" == /usr/local/bin/communico ]]; then
      printf 'publish\n' >> "$c/order"
      [[ "$APP_FAULT" != publication ]] || return 54
    fi
    command mv "$@"
  }
  systemctl() {
    case "$1" in
      show)
        cat "$c/recovery-state"
        return
        ;;
      start | enable)
        printf '%s\n' "$1" >> "$c/order"
        printf '%s %s\n' "$(communico_digest "$c/local/bin/communico")" \
          "$(cat "$c/root/.communico" 2> /dev/null || printf absent)" >> "$c/start-observations"
        if [[ "$APP_FAULT" == start ]]; then
          printf 'inactive\n' > "$c/recovery-state"
          stat -c '%i' "$c/local/bin/communico" > "$c/failed-start"
          return 53
        fi
        ;;
      *) printf '%s\n' "$1" >> "$c/order" ;;
    esac
    if [[ "$1" == start || "$1" == stop ]]; then
      runtime_hooks_recovery_service "$@"
    else
      printf '%s\n' "$*" >> "$c/services"
    fi
  }
}

communico_digest() {
  local result
  result=$(sha256sum "$1") || return $?
  printf '%s\n' "${result%% *}"
}

communico_saved_state() {
  local path
  for path in "$c/etc/systemd/system/communico.service" "$c/etc/systemd/system/communico.service.d/operator.conf" \
    "$c/app-state" "$c/app-state/config/communico.toml" "$c/app-state/.store/events" \
    "$c/app-state/.media/item" "$c/app-state/.communico-native/lib" "$c/app-state/.store/facade-tls/pairing.json"; do
    [[ -e "$path" ]] || continue
    stat -c '%a %u:%g %i %n' "$path"
    if [[ -f "$path" ]]; then sha256sum "$path"; fi
  done
}

runtime_hooks_setup() {
  local arch=amd64 version=2.0.0 initial=active
  case "$variant" in
    fresh-arm64) arch=arm64 ;;
    unsupported) arch=i386 ;;
    fresh-pin) version=0.1.3 ;;
    version) version=9.0.0 ;;
    stopped) initial=inactive ;;
  esac
  printf '%s\n' "$arch" > "$c/architecture"
  local log
  for log in requests downloads order start-observations install-pin; do : > "$c/$log"; done
  if [[ "$variant" == fresh-pin ]]; then printf 'v0.1.3\n' > "$c/install-pin"; fi
  printf '#!/usr/bin/env bash\n[[ "$*" == --version ]] || exit 64\nprintf "version\\n" >> %q\nprintf "communico %%s\\n" %q\n' \
    "$c/order" "$version" > "$c/payload/consumer"
  chmod 0755 "$c/payload/consumer"
  [[ "$role" == update ]] || return 0

  mkdir -p "$c/local/bin" "$c/etc/systemd/system/communico.service.d" \
    "$c/app-state/"{config,.store/facade-tls,.media,.communico-native}
  printf 'existing unit\n' > "$c/etc/systemd/system/communico.service"
  printf '[Service]\nEnvironment=OPERATOR_SETTING=kept\n' > "$c/etc/systemd/system/communico.service.d/operator.conf"
  printf 'old config\n' > "$c/app-state/config/communico.toml"
  printf 'old store\n' > "$c/app-state/.store/events"
  printf 'old media\n' > "$c/app-state/.media/item"
  printf 'old native cache\n' > "$c/app-state/.communico-native/lib"
  printf 'old pairing\n' > "$c/app-state/.store/facade-tls/pairing.json"
  chmod 0640 "$c/app-state/config/communico.toml"
  command chown -R 105:106 "$c/app-state"
  printf '#!/bin/sh\nprintf "communico 1.0.0\\n"\n' > "$c/local/bin/communico"
  chmod 0755 "$c/local/bin/communico"
  communico_digest "$c/local/bin/communico" > "$c/old-digest"
  stat -c '%a %u:%g %i' "$c/local/bin/communico" > "$c/old-metadata"
  case "$variant" in
    no-update | force | start-same) printf '2.0.0\n' ;;
    *) printf '1.0.0\n' ;;
  esac > "$c/root/.communico"
  command cp "$c/root/.communico" "$c/old-marker"
  case "$variant" in
    force | start-same) printf 'interrupted same-version update\n' > "$c/state/communico" ;;
    missing-binary) mv "$c/local/bin/communico" "$c/absent-binary" ;;
    missing-unit) mv "$c/etc/systemd/system/communico.service" "$c/absent-unit" ;;
    missing-state) mv "$c/app-state" "$c/absent-state" ;;
  esac
  communico_saved_state > "$c/saved-state"
  runtime_hooks_recovery_setup communico "$initial" "$c/local/bin"
}

communico_assert_published() {
  check "$(communico_digest "$c/local/bin/communico")" "$(communico_digest "$c/payload/consumer")" 'Publishes verified executable bytes'
  check "$(stat -c '%a %u:%g' "$c/local/bin/communico")" '755 0:0' 'Published executable is root-owned and executable'
}

communico_assert_install() {
  local version=2.0.0 arch=x86_64 unit=$c/etc/systemd/system/communico.service line
  if [[ "$variant" == fresh-pin ]]; then version=0.1.3; fi
  if [[ "$variant" == fresh-arm64 ]]; then arch=arm64; fi
  if [[ "$expected" != 0 ]]; then
    check "$(cat "$c/order")" "$([[ "$variant" == fresh-invalid ]] && printf 'binary\nchecksums' || true)" 'Rejected install never executes, publishes or starts the binary'
    check "$(find "$c/local/bin" "$c/root" -mindepth 1 -maxdepth 1 -name '*communico*')" '' 'Rejected install leaves no executable or release marker'
    return
  fi
  communico_assert_published
  check "$(cat "$c/packages")" 'install -y ca-certificates curl openssl' 'Installs only required packages'
  check "$(cat "$c/account")" "--system --user-group --home-dir $c/app-state --shell /usr/sbin/nologin communico" 'Creates the service system account'
  check "$(stat -c '%a %u:%g' "$unit")" '644 0:0' 'Unit ownership and mode'
  for line in User=communico Group=communico StateDirectory=communico StateDirectoryMode=0750 \
    "WorkingDirectory=$c/app-state" "ExecStart=$c/local/bin/communico serve" \
    "Environment=\"TMPDIR=$c/tmp\"" AmbientCapabilities=CAP_NET_BIND_SERVICE \
    CapabilityBoundingSet=CAP_NET_BIND_SERVICE NoNewPrivileges=yes Restart=on-failure RestartSec=2 \
    TimeoutStopSec=60 WantedBy=multi-user.target; do
    check "$(grep -Fx "$line" "$unit" || true)" "$line" "Unit sets $line"
  done
  check "$(test -e "$c/app-state" && printf present || printf absent)" absent 'Leaves application setup and data to Communico'
  check "$(cat "$c/start-observations")" "$(communico_digest "$c/payload/consumer") absent" 'First start sees verified binary before marker publication'
  check "$(cat "$c/root/.communico")" "$version" 'Install marks the normalized release after start'
  check "$(cat "$c/order")" $'binary\nchecksums\nversion\npublish\ndaemon-reload\nenable' 'Install verifies before publication and service activation'
  check "$(cat "$c/downloads")" "$(printf '%s\n' "https://fixture.invalid/v$version/communico-linux-$arch" "https://fixture.invalid/v$version/SHA256SUMS")" 'Install fetches exact architecture and associated checksum asset'
  if [[ "$variant" == fresh-pin ]]; then
    check "$(cat "$c/requests")" 'https://api.github.com/repos/thrudhame/communico/releases/tags/v0.1.3' 'Cold installer honors the explicit v0.1.3 pin'
  fi
}

runtime_hooks_assert() {
  check "$(find "$c/tmp" -maxdepth 1 -type d -name 'communico.*')" '' 'Releases the private staging directory'
  if [[ "$role" == install ]]; then
    communico_assert_install
    return
  fi

  check "$(communico_saved_state)" "$(cat "$c/saved-state")" 'Preserves application, unit and drop-in bytes, inodes, owners and modes'
  case "$variant" in
    selected | force | stopped)
      communico_assert_published
      check "$(cat "$c/root/.communico")" 2.0.0 'Successful replacement advances the normalized marker'
      check "$(cat "$c/downloads")" $'https://fixture.invalid/v2.0.0/communico-linux-x86_64\nhttps://fixture.invalid/v2.0.0/SHA256SUMS' 'Fetches the checked tag and its checksum asset'
      check "$(grep -c '/releases/latest$' "$c/requests" || true)" 1 'Resolves moving latest only once'
      check "$(grep -c '/releases/tags/v2.0.0$' "$c/requests" || true)" 1 'Fetches the same raw tag selected by the checker'
      if [[ "$variant" == stopped ]]; then
        check "$(cat "$c/order")" $'binary\nchecksums\nversion\npublish' 'Operator-stopped service is left stopped'
        check "$(cat "$c/recovery-state")" inactive 'Update completes with the service stopped'
      else
        check "$(cat "$c/order")" $'binary\nchecksums\nversion\nstop\npublish\nstart' 'Verifies executable before interrupting the service'
        check "$(cat "$c/start-observations")" "$(communico_digest "$c/payload/consumer") $(cat "$c/old-marker")" 'Service starts with the new bytes before the marker advances'
      fi
      ;;
    *)
      check "$(cat "$c/root/.communico")" "$(cat "$c/old-marker")" 'No-op or failure leaves the old marker intact'
      case "$variant" in
        start | start-same)
          communico_assert_published
          check "$(cat "$c/order")" $'binary\nchecksums\nversion\nstop\npublish\nstart' 'Failed start follows validation and publication'
          sha256sum "$c/local/sbin/update" > "$c/frozen-update"
          ;;
        missing-binary) check "$(cat "$c/order")" '' 'Missing executable is rejected before effects' ;;
        *)
          check "$(communico_digest "$c/local/bin/communico")" "$(cat "$c/old-digest")" 'Unpublished executable keeps its bytes'
          check "$(stat -c '%a %u:%g %i' "$c/local/bin/communico")" "$(cat "$c/old-metadata")" 'Unpublished executable retains inode and permissions'
          local expected_order=''
          case "$variant" in
            download | missing-sums) expected_order=binary ;;
            sums-download | missing-entry | duplicate-entry | malformed-entry | mismatch) expected_order=$'binary\nchecksums' ;;
            version) expected_order=$'binary\nchecksums\nversion' ;;
            publication) expected_order=$'binary\nchecksums\nversion\nstop\npublish\nstart' ;;
          esac
          check "$(cat "$c/order")" "$expected_order" 'No-op or failure stops at its owning stage'
          if [[ "$variant" == publication ]]; then
            check "$(cat "$c/start-observations")" "$(cat "$c/old-digest") $(cat "$c/old-marker")" 'Failed atomic publication restarts the original executable'
          fi
          ;;
      esac
      ;;
  esac
}

runtime_hooks_retry_needed() { [[ "$variant" == start || "$variant" == start-same ]]; }

runtime_hooks_retry_assert() {
  communico_assert_published
  check "$(cat "$c/root/.communico")" 2.0.0 'Pending retry marks the verified release'
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/frozen-update")" 'Retry uses the same frozen update command'
  check "$(cat "$c/order")" $'binary\nchecksums\nversion\npublish' 'Pending retry redeploys while the service is no longer active'
  check "$(test "$(stat -c '%i' "$c/local/bin/communico")" != "$(cat "$c/failed-start")" && printf replaced)" replaced 'Pending retry replaces the executable even for a same-version release'
  check "$(communico_saved_state)" "$(cat "$c/saved-state")" 'Pending retry preserves all operator state'
}

runtime_hooks_main "$@"
