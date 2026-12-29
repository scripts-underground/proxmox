#!/usr/bin/env bash
# Cold bundles use real release selection, publication and pending ownership.
# HTTP responses, package/account setup and the service manager are modeled.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/harness.sh"

app=communico
script_type=lxc
variants=(fresh fresh-arm64 fresh-pin fresh-pin-alias fresh-invalid unsupported selected raw-alias no-update force checker download
  sums-download missing-sums missing-entry duplicate-entry malformed-entry mismatch version
  publication stopped failed owed-only start start-same marker-write unsafe-parent unsafe-directory
  marker-symlink marker-hardlink marker-owner marker-mode missing-binary missing-unit missing-state)
hook_paths=(/var/lib/communico app-state /usr/local/bin/communico local/bin/communico
  /var/lib/scripts-underground operations)

runtime_hooks_variant() {
  case "$variant" in
    fresh-arm64 | fresh-pin | fresh-pin-alias | fresh-invalid | unsupported) role=install ;;
  esac
  case "$variant" in
    fresh-invalid) fault=mismatch ;;
    fresh-pin-alias) fault=install-alias ;;
    start-same) fault=start ;;
    raw-alias | checker | sums-download | missing-sums | missing-entry | duplicate-entry | malformed-entry | mismatch | version | publication | start | marker-write) fault=$variant ;;
  esac
}

runtime_hooks_expected() {
  case "$variant" in
    unsupported) expected=65 ;;
    checker) expected=17 ;;
    sums-download) expected=22 ;;
    fresh-invalid | raw-alias | missing-sums | missing-entry | duplicate-entry | malformed-entry | mismatch | version) expected=250 ;;
    publication | marker-write | unsafe-* | marker-*) expected=252 ;;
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
  if [[ "$APP_FAULT" == raw-alias && "$url" == */releases/tags/v2.0.0 ||
    "$APP_FAULT" == install-alias && "$url" == */releases/tags/v0.1.3 ]]; then
    printf '404'
    return 0
  fi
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
  restart_marker="$c/operations/communico-update/restart-required"
  model_arch=$(cat "$c/architecture")
  asset=communico-linux-x86_64
  [[ "$model_arch" != arm64 ]] || asset=communico-linux-arm64
  if [[ -s "$c/install-pin" ]]; then
    # lxc-attach receives the creator's APPLICATION_VERSION export.
    export APPLICATION_VERSION
    APPLICATION_VERSION=$(cat "$c/install-pin")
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
      [[ "$APP_FAULT" != publication && "$APP_FAULT" != restore-failed ]] || return 54
    fi
    if [[ "${!#}" == "$restart_marker" && "$APP_FAULT" == marker-write ]]; then
      return 54
    fi
    command mv "$@"
  }
  rm() {
    if [[ "${!#}" == "$restart_marker" && "$APP_FAULT" == marker-cleanup ]]; then
      return 54
    fi
    command rm "$@"
  }
  systemctl() {
    case "$1" in
      show)
        cat "$c/recovery-state"
        return
        ;;
      is-active)
        if [[ "$APP_FAULT" == state-check ]]; then
          printf 'inactive\n' > "$c/recovery-state"
          return 3
        fi
        runtime_hooks_recovery_service "$@"
        return
        ;;
      stop)
        printf 'stop\n' >> "$c/order"
        if [[ -f "$restart_marker" ]]; then stat -c '%u:%g:%a:%h' "$restart_marker" >> "$c/stop-markers"; fi
        runtime_hooks_recovery_service "$@"
        if [[ "$APP_FAULT" == interrupted ]]; then kill -KILL "$BASHPID"; fi
        return 0
        ;;
      start | enable)
        printf '%s\n' "$1" >> "$c/order"
        printf '%s %s\n' "$(communico_digest "$c/local/bin/communico")" \
          "$(cat "$c/root/.communico" 2> /dev/null || printf absent)" >> "$c/start-observations"
        if [[ "$APP_FAULT" == start || "$APP_FAULT" == restore-failed ]]; then
          printf 'inactive\n' > "$c/recovery-state"
          return 53
        fi
        ;;
      *) printf '%s\n' "$1" >> "$c/order" ;;
    esac
    if [[ "$1" == start ]]; then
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
    fresh-pin | fresh-pin-alias) version=0.1.3 ;;
    version) version=9.0.0 ;;
    stopped) initial=inactive ;;
    failed | owed-only) initial=failed ;;
  esac
  printf '%s\n' "$arch" > "$c/architecture"
  local log
  for log in requests downloads order start-observations stop-markers install-pin; do : > "$c/$log"; done
  if [[ "$variant" == fresh-pin* ]]; then printf 'v0.1.3\n' > "$c/install-pin"; fi
  printf '#!/usr/bin/env bash\n[[ "$*" == --version ]] || exit 64\nprintf "version\\n" >> %q\nprintf "communico %%s\\n" %q\n' \
    "$c/order" "$version" > "$c/payload/consumer"
  chmod 0755 "$c/payload/consumer"
  [[ "$role" == update ]] || return 0

  mkdir -p "$c/local/bin" "$c/etc/systemd/system/communico.service.d" \
    "$c/app-state/"{config,.store/facade-tls,.media,.communico-native} "$c/operations"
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
    no-update | force | start-same | owed-only) printf '2.0.0\n' ;;
    *) printf '1.0.0\n' ;;
  esac > "$c/root/.communico"
  command cp "$c/root/.communico" "$c/old-marker"
  case "$variant" in
    force | start-same) printf 'interrupted same-version update\n' > "$c/state/communico" ;;
    missing-binary) mv "$c/local/bin/communico" "$c/absent-binary" ;;
    missing-unit) mv "$c/etc/systemd/system/communico.service" "$c/absent-unit" ;;
    missing-state) mv "$c/app-state" "$c/absent-state" ;;
  esac
  restart_marker="$c/operations/communico-update/restart-required"
  case "$variant" in
    unsafe-parent) chmod 0777 "$c/operations" ;;
    unsafe-directory) ln -s "$c/external" "${restart_marker%/*}" ;;
    owed-only | marker-symlink | marker-hardlink | marker-owner | marker-mode)
      mkdir -m 0700 "${restart_marker%/*}"
      if [[ "$variant" == marker-symlink ]]; then
        ln -s "$c/external/nonexistent" "$restart_marker"
      else
        (
          umask 077
          : > "$restart_marker"
        )
        case "$variant" in
          marker-hardlink) ln "$restart_marker" "$c/external/extra-link" ;;
          marker-owner) command chown 105 "$restart_marker" ;;
          marker-mode) chmod 0644 "$restart_marker" ;;
        esac
      fi
      ;;
  esac
  communico_saved_state > "$c/saved-state"
  runtime_hooks_recovery_setup communico "$initial" "$c/local/bin"
}

communico_assert_published() {
  check "$(communico_digest "$c/local/bin/communico")" "$(communico_digest "$c/payload/consumer")" 'Publishes verified executable bytes'
  check "$(stat -c '%a %u:%g' "$c/local/bin/communico")" '755 0:0' 'Published executable is root-owned and executable'
}

communico_assert_install() {
  local version=2.0.0 arch=x86_64 unit=$c/etc/systemd/system/communico.service line tag=v2.0.0
  if [[ "$variant" == fresh-pin* ]]; then
    version=0.1.3
    tag=v0.1.3
  fi
  if [[ "$variant" == fresh-pin-alias ]]; then tag=0.1.3; fi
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
  if [[ "$variant" == fresh-pin* ]]; then
    check "$(grep -c '^Environment=COMMUNICO_ADMIN_HTTP_PORT=80$' "$unit" || true)" 1 'Pre-0.2 pinned installs retain their supported port setting'
    check "$(grep -c '^Environment=COMMUNICO_SETUP_DEFAULT_ADMIN_BIND=' "$unit" || true)" 0 'Pre-0.2 pins do not receive an unsupported environment name'
  else
    check "$(grep -c '^Environment=COMMUNICO_SETUP_DEFAULT_ADMIN_BIND=0.0.0.0$' "$unit" || true)" 1 'Current setup suggests the LAN Admin bind'
    check "$(grep -c '^Environment=COMMUNICO_ADMIN_HTTP_PORT=' "$unit" || true)" 0 'Wizard owns the saved Admin port, without a permanent environment override'
  fi
  check "$(test -e "$c/app-state" && printf present || printf absent)" absent 'Leaves application setup and data to Communico'
  check "$(cat "$c/start-observations")" "$(communico_digest "$c/payload/consumer") absent" 'First start sees verified binary before marker publication'
  check "$(cat "$c/root/.communico")" "$version" 'Install marks the normalized release after start'
  check "$(cat "$c/order")" $'binary\nchecksums\nversion\npublish\ndaemon-reload\nenable' 'Install verifies before publication and service activation'
  check "$(cat "$c/downloads")" "$(printf '%s\n' "https://fixture.invalid/$tag/communico-linux-$arch" "https://fixture.invalid/$tag/SHA256SUMS")" 'Install fetches exact architecture and associated checksum asset'
  if [[ "$variant" == fresh-pin ]]; then
    check "$(cat "$c/requests")" 'https://api.github.com/repos/thrudhame/communico/releases/tags/v0.1.3' 'Cold installer honors the explicit v0.1.3 pin'
  elif [[ "$variant" == fresh-pin-alias ]]; then
    check "$(cat "$c/requests")" $'https://api.github.com/repos/thrudhame/communico/releases/tags/v0.1.3\nhttps://api.github.com/repos/thrudhame/communico/releases/tags/0.1.3' 'Cold installer still accepts a numeric tag alias'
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
    selected | force | stopped | failed | owed-only)
      communico_assert_published
      check "$(cat "$c/root/.communico")" 2.0.0 'Successful replacement advances the normalized marker'
      check "$(cat "$c/downloads")" $'https://fixture.invalid/v2.0.0/communico-linux-x86_64\nhttps://fixture.invalid/v2.0.0/SHA256SUMS' 'Fetches the checked tag and its checksum asset'
      check "$(grep -c '/releases/latest$' "$c/requests" || true)" 1 'Resolves moving latest only once'
      check "$(grep -c '/releases/tags/v2.0.0$' "$c/requests" || true)" 1 'Fetches the same raw tag selected by the checker'
      if [[ "$variant" == stopped || "$variant" == failed ]]; then
        check "$(cat "$c/order")" $'binary\nchecksums\nversion\npublish' 'Operator-stopped service is left stopped'
        check "$(cat "$c/recovery-state")" "$(cat "$c/recovery-initial")" 'Update preserves service state without an obligation'
      elif [[ "$variant" == owed-only ]]; then
        check "$(cat "$c/order")" $'binary\nchecksums\nversion\npublish\nstart' 'Existing obligation forces same-version replacement and start without generic pending'
        check "$(cat "$c/recovery-state")" active 'Existing obligation restores a failed service'
      else
        check "$(cat "$c/order")" $'binary\nchecksums\nversion\nstop\npublish\nstart' 'Verifies executable before interrupting the service'
        check "$(cat "$c/stop-markers")" 0:0:600:1 'Stop observes a private single-link obligation'
        check "$(cat "$c/start-observations")" "$(communico_digest "$c/payload/consumer") $(cat "$c/old-marker")" 'Service starts with the new bytes before the marker advances'
      fi
      check "$(communico_marker_state)" absent 'Successful publication discharges the restart obligation'
      ;;
    *)
      check "$(cat "$c/root/.communico")" "$(cat "$c/old-marker")" 'No-op or failure leaves the old marker intact'
      case "$variant" in
        start | start-same)
          communico_assert_published
          check "$(cat "$c/order")" $'binary\nchecksums\nversion\nstop\npublish\nstart' 'Failed start follows validation and publication'
          check "$(cat "$c/stop-markers")" 0:0:600:1 'Records obligation before a stop that fails to recover'
          check "$(communico_marker_state)" present 'Failed start retains the restart obligation'
          ;;
        missing-binary) check "$(cat "$c/order")" '' 'Missing executable is rejected before effects' ;;
        *)
          check "$(communico_digest "$c/local/bin/communico")" "$(cat "$c/old-digest")" 'Unpublished executable keeps its bytes'
          check "$(stat -c '%a %u:%g %i' "$c/local/bin/communico")" "$(cat "$c/old-metadata")" 'Unpublished executable retains inode and permissions'
          local expected_order=''
          case "$variant" in
            download | missing-sums | raw-alias) expected_order=binary ;;
            sums-download | missing-entry | duplicate-entry | malformed-entry | mismatch) expected_order=$'binary\nchecksums' ;;
            version) expected_order=$'binary\nchecksums\nversion' ;;
            marker-write) expected_order=$'binary\nchecksums\nversion' ;;
            publication) expected_order=$'binary\nchecksums\nversion\nstop\npublish\nstart' ;;
          esac
          check "$(cat "$c/order")" "$expected_order" 'No-op or failure stops at its owning stage'
          if [[ "$variant" == publication ]]; then
            check "$(cat "$c/start-observations")" "$(cat "$c/old-digest") $(cat "$c/old-marker")" 'Failed atomic publication restarts the original executable'
            check "$(communico_marker_state)" absent 'Successful old executable restoration discharges the obligation'
          elif [[ "$variant" == marker-write ]]; then
            check "$(communico_marker_state)" absent 'Failed recording does not publish an obligation'
            check "$(find "${restart_marker%/*}" -mindepth 1 -print)" '' 'Failed recording removes its private temporary file'
          elif [[ "$variant" == unsafe-* || "$variant" == marker-* ]]; then
            check "$(cat "$c/requests")" '' 'Unsafe operational state is refused before any release check'
          elif [[ "$variant" == raw-alias ]]; then
            check "$(cat "$c/requests")" $'https://api.github.com/repos/thrudhame/communico/releases/latest\nhttps://api.github.com/repos/thrudhame/communico/releases/tags/v2.0.0\nhttps://api.github.com/repos/thrudhame/communico/releases/tags/2.0.0' 'Rejects substituted raw tag before staged execution'
          fi
          ;;
      esac
      ;;
  esac
}

communico_marker_state() {
  if [[ -f "$restart_marker" ]]; then printf present; else printf absent; fi
}

communico_prepare_retry() {
  sha256sum "$c/local/sbin/update" > "$c/frozen-update"
  stat -c '%i' "$c/local/bin/communico" > "$c/failed-inode"
  : > "$c/requests"
  : > "$c/order"
  : > "$c/start-observations"
}

runtime_hooks_retry_needed() {
  [[ "$variant" == start || "$variant" == start-same ]] || return 1
  communico_prepare_retry
}

runtime_hooks_retry_assert() {
  local expected_order=$'binary\nchecksums\nversion\npublish\nstart'
  if [[ "$variant" == marker-cleanup ]]; then expected_order=$'binary\nchecksums\nversion\nstop\npublish\nstart'; fi
  communico_assert_published
  check "$(cat "$c/root/.communico")" 2.0.0 'Pending retry marks the verified release'
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/frozen-update")" 'Retry uses the same frozen update command'
  check "$(cat "$c/order")" "$expected_order" 'Pending retry redeploys and starts the service'
  check "$(cat "$c/start-observations")" "$(communico_digest "$c/payload/consumer") $(cat "$c/old-marker")" 'Retry starts verified bytes before version marker advancement'
  check "$(cat "$c/recovery-state")" active 'Pending retry restores active service'
  check "$(test "$(stat -c '%i' "$c/local/bin/communico")" != "$(cat "$c/failed-inode")" && printf replaced)" replaced 'Pending retry replaces the executable even for a same-version release'
  check "$(communico_marker_state)" absent 'Pending retry discharges the restart obligation'
  check "$(communico_saved_state)" "$(cat "$c/saved-state")" 'Pending retry preserves all operator state'
}

runtime_hooks_more_cases() {
  # These failures intentionally leave different service states with the same
  # executable bytes; assert their app-specific restart obligations directly.
  local status wanted service order
  role=update
  for mode in yes no; do
    for variant in restore-failed interrupted state-check marker-cleanup; do
      c="$work/$app-$mode-$variant"
      mkdir -p "$c/"{payload,external,root,state}
      : > "$c/services"
      runtime_hooks_setup
      runtime_hooks_prepare
      wanted=252 service=inactive order=$'binary\nchecksums\nversion\nstop\npublish\nstart'
      case "$variant" in
        interrupted)
          wanted=137
          order=$'binary\nchecksums\nversion\nstop'
          ;;
        state-check) wanted=3 ;;
        marker-cleanup) service=active ;;
      esac
      status=0
      runtime_hooks_invoke update "$variant" "$c/output" "$c/build.log" "$c/errors.log" || status=$?
      check "$status" "$wanted" "$app/$mode/$variant cold hook status"
      check "$(cat "$c/order")" "$order" "$variant stops at the failing operation"
      check "$(cat "$c/recovery-state")" "$service" "$variant observed service state"
      check "$(cat "$c/stop-markers")" 0:0:600:1 "$variant records the obligation before stop"
      check "$(communico_marker_state)" present "$variant retains the activation obligation"
      check "$(cat "$c/state/communico" 2> /dev/null)" normal "$variant retains framework pending"
      check "$(cat "$c/root/.communico")" "$(cat "$c/old-marker")" "$variant does not advance the installed release"
      case "$variant" in
        interrupted | restore-failed)
          check "$(communico_digest "$c/local/bin/communico")" "$(cat "$c/old-digest")" "$variant retains the original executable"
          check "$(stat -c '%a %u:%g %i' "$c/local/bin/communico")" "$(cat "$c/old-metadata")" "$variant keeps the original executable inode"
          if [[ "$variant" == restore-failed ]]; then
            check "$(cat "$c/start-observations")" "$(cat "$c/old-digest") $(cat "$c/old-marker")" 'Failed restoration tried the unchanged executable'
          fi
          ;;
        *) communico_assert_published ;;
      esac
      check "$(communico_saved_state)" "$(cat "$c/saved-state")" "$variant leaves operator state untouched"
      communico_prepare_retry
      status=0
      runtime_hooks_invoke update none "$c/retry-output" "$c/retry.log" "$c/retry-errors.log" || status=$?
      check "$status" 0 "$app/$mode/$variant cold pending retry succeeds"
      check "$(test -e "$c/state/communico" && printf present || printf absent)" absent "$variant retry clears framework pending"
      runtime_hooks_retry_assert
    done
  done
}

runtime_hooks_main "$@"
