#!/usr/bin/env bash
# Cold production bundles, actual release/checksum/publication/pending owners.
# Package/accounts, HTTP and systemd are modeled; this is not native Altay proof.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/harness.sh"

app=altay
script_type=lxc
variants=(fresh fresh-arm64 fresh-pin fresh-mismatch fresh-version fresh-download
  fresh-sums-download fresh-missing-sums fresh-malformed-entry fresh-duplicate-entry
  unsupported selected no-update force stopped ancestor-symlink nested-links optional-absent directory-content
  checker download sums-download missing-sums duplicate-sums missing-entry duplicate-entry
  malformed-entry mismatch version selected-tag backup publication start state-query
  context-query context-reload context-root context-network context-exec context-user context-missing
  context-env context-env-empty context-unit-environment context-toml context-env-timestamp
  context-ancestor-repoint context-link-drift-before-backup context-link-drift-before-stop
  context-optional-appears context-optional-disappears context-cycle context-nonregular
  context-missing-file context-process context-drift-before-backup context-drift-before-stop
  custom-user unsafe-backups backup-symlink
  marker-write unsafe-parent marker-symlink missing-binary missing-unit missing-state)
hook_paths=(/var/lib/altay app-state /var/backups/altay backups
  /usr/local/bin/altay local/bin/altay /var/lib/scripts-underground operations /proc proc)

runtime_hooks_variant() {
  case "$variant" in fresh-* | unsupported) role=install ;; esac
  case "$variant" in
    fresh* | selected | no-update | force | stopped | ancestor-symlink | nested-links | optional-absent | custom-user | unsupported | missing-* | unsafe-parent | marker-symlink) ;;
    *) fault=$variant ;;
  esac
  case "$variant" in missing-sums | missing-entry) fault=$variant ;; esac
  case "$variant" in
    fresh-mismatch | fresh-version | fresh-download | fresh-sums-download | fresh-missing-sums | fresh-malformed-entry | fresh-duplicate-entry)
      fault=${variant#fresh-}
      ;;
  esac
}

runtime_hooks_expected() {
  case "${variant#fresh-}" in
    context-query) expected=54 ;;
    unsupported | context-*) expected=65 ;;
    checker) expected=17 ;;
    sums-download) expected=22 ;;
    missing-sums | duplicate-sums | missing-entry | duplicate-entry | malformed-entry | mismatch | version | selected-tag) expected=250 ;;
    backup) expected=51 ;;
    publication | marker-write | unsafe-parent | marker-symlink | unsafe-backups | backup-symlink) expected=252 ;;
    start) expected=53 ;;
    state-query) expected=54 ;;
    health | missing-binary | missing-unit | missing-state) expected=1 ;;
  esac
}

altay_release_http() {
  [[ "$APP_FAULT" != checker ]] || return 17
  local output='' format='' url='' tag=v0.1.0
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
    */releases/latest) [[ $(grep -c '/releases/latest$' "$c/requests") == 1 ]] || tag=v9.0.0 ;;
    */releases/tags/*) tag=${url##*/} ;;
    *) return 22 ;;
  esac
  if [[ "$APP_FAULT" == selected-tag && "$url" == */releases/tags/* ]]; then tag=v8.0.0; fi
  jq -n --arg tag "$tag" --arg fault "$APP_FAULT" '
    {tag_name: $tag, assets: (["altay-linux-x86_64", "altay-linux-arm64"] +
      (if $fault == "missing-sums" then [] elif $fault == "duplicate-sums" then ["SHA256SUMS", "SHA256SUMS"]
       else ["SHA256SUMS"] end) |
      map({name: ., browser_download_url: ("https://fixture.invalid/" + $tag + "/" + .)}))}
  ' > "${output:-/dev/stdout}"
  [[ -z "$format" ]] || printf 200
}

altay_download() {
  local destination=$1 name=${2##*/} hash
  printf '%s\n' "$2" >> "$c/downloads"
  case "$name" in
    altay-linux-*)
      printf 'binary\n' >> "$c/order"
      [[ "$APP_FAULT" != download ]] || return 22
      command cp "$c/payload/consumer" "$destination"
      if [[ "$APP_FAULT" == context-drift-before-backup ]]; then
        printf '# concurrent edit\n' >> "$c/etc/altay/operator/settings file.toml"
      fi
      if [[ "$APP_FAULT" == context-process ]]; then
        printf '12 (altay) S %s 999\n' "$(printf '0 %.0s' {1..18})" > "$c/proc/12/stat"
      fi
      case "$APP_FAULT" in
        context-link-drift-before-backup) altay_repoint_fixture ;;
        context-optional-appears) printf '# newly present\n' > "$c/etc/altay/operator/optional.env" ;;
        context-optional-disappears) rm "$c/etc/altay/operator/optional.env" ;;
        directory-content) printf 'unrelated sibling\n' > "$c/etc/altay/operator/unrelated" ;;
      esac
      ;;
    SHA256SUMS)
      printf 'checksums\n' >> "$c/order"
      [[ "$APP_FAULT" != sums-download ]] || return 22
      hash=$(sha256sum "$c/payload/consumer")
      hash=${hash%% *}
      [[ "$APP_FAULT" != mismatch ]] || printf -v hash '%064d' 0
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

altay_repoint_fixture() {
  ln -sfn old-b "$c/etc/altay/operator/current"
}

runtime_hooks_model() {
  restart_marker="$c/operations/altay-update/restart-required"
  asset=altay-linux-x86_64
  [[ "$(cat "$c/architecture")" != arm64 ]] || asset=altay-linux-arm64
  if [[ -s "$c/install-pin" ]]; then export APPLICATION_VERSION=v0.1.0; fi
  curl() { altay_release_http "$@"; }
  curl_download() { altay_download "$@"; }
  dpkg() {
    if [[ "$*" == --print-architecture ]]; then cat "$c/architecture"; else command dpkg "$@"; fi
  }
  apt() { printf '%s\n' "$*" > "$c/packages"; }
  getent() {
    case "$*" in
      'hosts api.github.com') return 0 ;;
      'passwd altay') [[ -s "$c/account" ]] ;;
      'group altay') printf 'altay:x:105:\n' ;;
      'group alternate') printf 'alternate:x:106:\n' ;;
      *) command getent "$@" ;;
    esac
  }
  useradd() { printf '%s\n' "$*" > "$c/account"; }
  id() {
    case "$*" in
      '-u altay') printf '105\n' ;;
      '-u alternate') printf '106\n' ;;
      *) command id "$@" ;;
    esac
  }
  chown() { command chown "$@"; }
  stat() {
    if [[ "$APP_FAULT" == context-toml && "${!#}" == "$c/etc/altay/operator/settings file.toml" ||
      "$APP_FAULT" == context-env-timestamp && "${!#}" == "$c/etc/altay/environment" ||
      "$APP_FAULT" == context-ancestor-repoint && "${!#}" == "$c/etc/altay/operator/current" ]]; then
      case "$2" in
        %y | %z)
          printf '2030-01-01 00:00:00.123456001 +0000\n'
          return
          ;;
      esac
    fi
    command stat "$@"
  }
  install() {
    local argument mapped=()
    for argument in "$@"; do
      if [[ "$argument" == altay ]]; then mapped+=(105); else mapped+=("$argument"); fi
    done
    command install "${mapped[@]}"
  }
  busctl() {
    if [[ ! -e "$c/queried" ]]; then
      printf 'context\n' >> "$c/order"
      : > "$c/queried"
    fi
    [[ "$APP_FAULT" != context-query ]] || return 54
    cat "$c/context.json"
  }
  mv() {
    if [[ "$#" == 4 && "$3" == /usr/local/bin/.asset-file.* && "$4" == /usr/local/bin/altay ]]; then
      printf 'publish\n' >> "$c/order"
      [[ "$APP_FAULT" != publication ]] || return 54
    fi
    if [[ "${!#}" == "$restart_marker" && "$APP_FAULT" == marker-write ]]; then return 54; fi
    command mv "$@"
  }
  systemd-run() {
    local command_args=() argument after=0 environment=''
    printf 'invocation\n' >> "$c/cli-properties"
    printf '%s\n' "$@" >> "$c/cli-properties"
    for argument in "$@"; do
      case "$argument" in --property=Environment=*) environment=${argument#--property=Environment=} ;; esac
      if [[ "$after" == 1 ]]; then command_args+=("$argument"); fi
      if [[ "$argument" == -- ]]; then after=1; fi
    done
    if [[ "${command_args[0]}" == /usr/bin/env ]]; then
      cat "$c/probe.env"
      return
    fi
    case "${command_args[1]}" in
      backup)
        [[ "$*" != *--property=RuntimeMaxSec=* ]] || return 64
        [[ "$environment" == '"ALTAY_INSTALLATION=service" '* ]] || return 64
        printf 'backup\n' >> "$c/order"
        [[ "$APP_FAULT" != backup ]] || return 51
        command cp "$c/app-state/selected/altay.sqlite" "${command_args[2]}"
        if [[ "$APP_FAULT" == context-drift-before-stop ]]; then
          printf '# concurrent edit\n' >> "$c/etc/altay/operator/settings file.toml"
        fi
        if [[ "$APP_FAULT" == context-link-drift-before-stop ]]; then altay_repoint_fixture; fi
        ;;
      health)
        [[ " $* " == *' --property=RuntimeMaxSec=15 '* ]] || return 64
        printf 'health\n' >> "$c/order"
        if [[ "$APP_FAULT" == health ]]; then
          printf 'inactive\n' > "$c/recovery-state"
          SECONDS=$((SECONDS + 121))
          return 1
        fi
        ;;
      *) return 64 ;;
    esac
  }
  systemctl() {
    case "$1" in
      show)
        case "$2" in
          --property=NeedDaemonReload)
            if [[ "$APP_FAULT" == context-reload ]]; then printf yes; else printf no; fi
            ;;
          --property=JoinsNamespaceOf) ;;
          --property=ActiveState)
            [[ "$APP_FAULT" != state-query ]] || return 54
            cat "$c/recovery-state"
            ;;
          *) return 64 ;;
        esac
        return
        ;;
      stop)
        printf 'stop\n' >> "$c/order"
        [[ -f "$restart_marker" ]] || return 55
        stat -c '%u:%a:%h' "$restart_marker" > "$c/stop-marker"
        runtime_hooks_recovery_service "$@"
        ;;
      start)
        printf 'start\n' >> "$c/order"
        if [[ "$APP_FAULT" == start ]]; then
          printf 'inactive\n' > "$c/recovery-state"
          return 53
        fi
        runtime_hooks_recovery_service "$@"
        ;;
      is-active) runtime_hooks_recovery_service "$@" ;;
      *)
        printf '%s\n' "$1" >> "$c/order"
        printf '%s\n' "$*" >> "$c/services"
        ;;
    esac
  }
}

altay_digest() {
  local digest
  digest=$(sha256sum "$1") || return $?
  printf '%s\n' "${digest%% *}"
}

altay_saved_state() {
  local path
  for path in "$c/etc/systemd/system/altay.service" "$c/etc/systemd/system/altay.service.d/operator.conf" \
    "$c/etc/altay/operator/settings file.toml" "$c/etc/altay/environment" "$c/app-state/selected/altay.sqlite" \
    "$c/etc/altay/certificate.pem"; do
    [[ -f "$path" ]] || continue
    stat -c '%a %u:%g %i %n' "$path"
    sha256sum "$path"
  done
}

runtime_hooks_setup() {
  local arch=amd64 version=0.1.0 initial=active config="$c/etc/altay/operator/settings file.toml"
  case "$variant" in fresh-arm64) arch=arm64 ;; unsupported) arch=i386 ;; version | fresh-version) version=9.0.0 ;; stopped) initial=inactive ;; esac
  for log in requests downloads order cli-properties install-pin; do : > "$c/$log"; done
  printf '%s\n' "$arch" > "$c/architecture"
  [[ "$variant" != fresh-pin ]] || printf 'v0.1.0\n' > "$c/install-pin"
  printf '#!/usr/bin/env bash\n[[ "$*" == --version ]] || exit 64\nprintf "version\\n" >> %q\nprintf "altay %%s\\n" %q\n' \
    "$c/order" "$version" > "$c/payload/consumer"
  chmod 0755 "$c/payload/consumer"
  [[ "$role" == update ]] || return 0
  mkdir -p "$c/local/bin" "$c/etc/systemd/system/altay.service.d" "$c/etc/altay/operator" \
    "$c/app-state/selected" "$c/operations" "$c/backups"
  chmod 0700 "$c/backups"
  command chown 105:105 "$c/backups"
  printf 'existing unit\n' > "$c/etc/systemd/system/altay.service"
  printf '[Service]\nEnvironmentFile=%s/etc/altay/environment\n' "$c" > "$c/etc/systemd/system/altay.service.d/operator.conf"
  printf 'data = "%s/app-state/selected"\n' "$c" > "$c/etc/altay/operator/settings file.toml"
  printf 'ALTAY_HTTP_PORT=8097\n' > "$c/etc/altay/environment"
  printf 'private database with operator values\n' > "$c/app-state/selected/altay.sqlite"
  printf 'operator certificate\n' > "$c/etc/altay/certificate.pem"
  chmod 0600 "$c/app-state/selected/altay.sqlite"
  printf '#!/bin/sh\nprintf "altay fixture-old\\n"\n' > "$c/local/bin/altay"
  chmod 0755 "$c/local/bin/altay"
  altay_digest "$c/local/bin/altay" > "$c/old-digest"
  stat -c '%a %u:%g %i' "$c/local/bin/altay" > "$c/old-metadata"
  # Version markers are selection fixtures, not historical native releases.
  case "$variant" in no-update | force) printf '0.1.0\n' ;; *) printf 'fixture-old\n' ;; esac > "$c/root/.altay"
  command cp "$c/root/.altay" "$c/old-marker"
  [[ "$variant" != force ]] || printf interrupted > "$c/state/altay"
  case "$variant" in
    ancestor-symlink | nested-links | context-ancestor-repoint | context-link-drift-before-*)
      mkdir "$c/etc/altay/operator/old-a" "$c/etc/altay/operator/old-b"
      command cp "$config" "$c/etc/altay/operator/old-a/settings file.toml"
      command cp "$config" "$c/etc/altay/operator/old-b/settings file.toml"
      ln -s old-a "$c/etc/altay/operator/current"
      config="$c/etc/altay/operator/current/settings file.toml"
      if [[ "$variant" == nested-links ]]; then
        ln -s current "$c/etc/altay/operator/nested link"
        ln -s '../nested link/settings file.toml' "$c/etc/altay/operator/old-a/indirect.toml"
        config="$c/etc/altay/operator/old-a/indirect.toml"
      fi
      [[ "$variant" != context-ancestor-repoint ]] || altay_repoint_fixture
      ;;
    context-cycle)
      ln -s cycle "$c/etc/altay/operator/cycle"
      config="$c/etc/altay/operator/cycle/settings.toml"
      ;;
    context-nonregular)
      mkfifo "$c/etc/altay/operator/pipe.toml"
      config="$c/etc/altay/operator/pipe.toml"
      ;;
    context-optional-disappears) printf '# initially present\n' > "$c/etc/altay/operator/optional.env" ;;
  esac
  case "$variant" in
    missing-binary) mv "$c/local/bin/altay" "$c/absent-binary" ;;
    missing-unit) mv "$c/etc/systemd/system/altay.service" "$c/absent-unit" ;;
    missing-state) mv "$c/app-state" "$c/absent-state" ;;
    unsafe-parent) chmod 0777 "$c/operations" ;;
    marker-symlink)
      mkdir -m 0700 "$c/operations/altay-update"
      ln -s "$c/external/absent" "$c/operations/altay-update/restart-required"
      ;;
  esac
  local uid=105
  [[ "$variant" != custom-user ]] || uid=106
  mkdir -p "$c/proc/12"
  printf '12 (altay) S %s 123\n' "$(printf '0 %.0s' {1..18})" > "$c/proc/12/stat"
  printf 'Uid:\t%s\t%s\t%s\t%s\nGid:\t%s\t%s\t%s\t%s\n' "$uid" "$uid" "$uid" "$uid" "$uid" "$uid" "$uid" "$uid" > "$c/proc/12/status"
  ln -s "$c/local/bin/altay" "$c/proc/12/exe"
  ln -s "$c/etc/altay/operator" "$c/proc/12/cwd"
  printf '%s\0' "$c/local/bin/altay" serve > "$c/proc/12/cmdline"
  printf '%s\0' ALTAY_INSTALLATION=service "ALTAY_CONFIG=$config" \
    ALTAY_HTTP_PORT=8097 "TMPDIR=$c/tmp" > "$c/proc/12/environ"
  command cp "$c/proc/12/environ" "$c/probe.env"
  case "$variant" in
    context-env | context-unit-environment) printf '%s\0' "ALTAY_DATA=$c/second-valid-data" >> "$c/probe.env" ;;
    context-env-empty) printf '%s\0' ALTAY_OPTIONAL= >> "$c/probe.env" ;;
    context-missing-file) rm "$c/etc/altay/environment" ;;
    unsafe-backups) chmod 0755 "$c/backups" ;;
    backup-symlink)
      mv "$c/backups" "$c/old-backups"
      ln -s "$c/old-backups" "$c/backups"
      ;;
  esac
  jq -n --arg c "$c" --arg config "$config" --arg fault "$variant" '
    {type: "a{sv}", data: [{
      User: (if $fault == "context-user" then "root" elif $fault == "custom-user" then "alternate" else "altay" end),
      Group: (if $fault == "custom-user" then "alternate" else "altay" end), WorkingDirectory: ($c + "/etc/altay/operator"),
      MainPID: 12, ExecMainStartTimestamp: 1893456000123456, ExecMainStartTimestampMonotonic: 1230000,
      Environment: ["ALTAY_INSTALLATION=service", ("ALTAY_CONFIG=" + $config),
                    "UNRELATED_VALUE=space \"quote\" \\slash $literal"],
      EnvironmentFiles: ([[($c + "/etc/altay/environment"), false]] +
        (if ($fault | startswith("context-optional-")) or $fault == "optional-absent"
         then [[($c + "/etc/altay/operator/optional.env"), true]] else [] end)),
      PassEnvironment: [], UnsetEnvironment: [], SupplementaryGroups: [], UMask: 63,
      ExecStart: [[($c + "/local/bin/altay"),
                  [($c + "/local/bin/altay"), (if $fault == "context-exec" then "other" else "serve" end)], false]],
      ExecStartEx: [[($c + "/local/bin/altay"), [($c + "/local/bin/altay"), "serve"], []]],
      RootDirectory: (if $fault == "context-root" then "/custom-root" else "" end),
      RootImage: "", PAMName: "", NetworkNamespacePath: "",
      DynamicUser: false, PrivateNetwork: ($fault == "context-network")
    } | with_entries(.value = {data: .value}) |
      if $fault == "context-missing" then del(.WorkingDirectory) else . end]}
  ' > "$c/context.json"
  altay_saved_state > "$c/saved-state"
  runtime_hooks_recovery_setup altay "$initial" "$c/local/bin"
}

altay_assert_published() {
  check "$(altay_digest "$c/local/bin/altay")" "$(altay_digest "$c/payload/consumer")" 'Publishes exact verified bytes'
  check "$(stat -c '%a %u:%g' "$c/local/bin/altay")" '755 0:0' 'Executable stays root-owned'
}

runtime_hooks_assert() {
  check "$(find "$c/tmp" -maxdepth 1 -type d -name 'altay.*')" '' 'Owned stage is removed'
  if [[ "$role" == install ]]; then
    if [[ "$expected" != 0 ]]; then
      check "$(find "$c/local/bin" -name altay)" '' 'Rejected architecture has no executable'
      return
    fi
    altay_assert_published
    check "$(cat "$c/packages")" 'install -y ca-certificates curl libgcc-s1' 'Minimal executable dependencies'
    check "$(stat -c '%a' "$c/app-state")" 700 'Private initial state'
    check "$(stat -c '%a' "$c/backups")" 700 'Private managed backups'
    check "$(cat "$c/root/.altay")" 0.1.0 'Install marks selected version after health'
    check "$(cat "$c/order")" $'binary\nchecksums\nversion\npublish\ndaemon-reload\nenable\nhealth' 'Install validates, activates, checks native health, then marks'
    local line unit=$c/etc/systemd/system/altay.service arch=x86_64
    for line in User=altay Group=altay StateDirectoryMode=0700 UMask=0077 \
      RestartSec=5 TimeoutStopSec=30 AmbientCapabilities=CAP_NET_BIND_SERVICE \
      CapabilityBoundingSet=CAP_NET_BIND_SERVICE ProtectSystem=strict PrivateTmp=yes; do
      check "$(grep -Fx "$line" "$unit" || true)" "$line" "Unit sets $line"
    done
    [[ "$variant" != fresh-arm64 ]] || arch=arm64
    check "$(cat "$c/downloads")" "$(printf 'https://fixture.invalid/v0.1.0/altay-linux-%s\nhttps://fixture.invalid/v0.1.0/SHA256SUMS' "$arch")" 'Exact architecture and associated checksum'
    if [[ "$variant" == fresh-pin ]]; then
      check "$(cat "$c/requests")" 'https://api.github.com/repos/alexindigo/altay/releases/tags/v0.1.0' 'Explicit pin survives cold bundle'
    fi
    return
  fi
  case "$variant" in
    context-drift-before-backup | context-drift-before-stop) ;;
    *) check "$(altay_saved_state)" "$(cat "$c/saved-state")" 'Preserves all config/unit/certificate/data bytes and metadata' ;;
  esac
  if [[ "$expected" == 0 && "$variant" != no-update ]]; then
    altay_assert_published
    check "$(cat "$c/root/.altay")" 0.1.0 'Successful update advances marker'
    check "$(cat "$c/downloads")" $'https://fixture.invalid/v0.1.0/altay-linux-x86_64\nhttps://fixture.invalid/v0.1.0/SHA256SUMS' 'Deploys the checked release without resolving latest again'
    local backup
    local root="$c/backups"
    [[ "$variant" != custom-user ]] || root="$c/backups-106"
    backup=$(find "$root" -name home.sqlite)
    check "$(stat -c '%a:%u:%g' "$root")" "700:$([[ "$variant" == custom-user ]] && echo 106 || echo 105):$([[ "$variant" == custom-user ]] && echo 106 || echo 105)" 'Private root is traversable by selected service UID/GID'
    check "$(stat -c '%a:%u:%g' "$c/backups")" 700:105:105 'Original backups root stays private and unchanged'
    check "$(cat "$backup")" "$(cat "$c/app-state/selected/altay.sqlite")" 'Native backup consumes selected database'
    check "$(find "$c/operations/altay-update" -name executable -exec sha256sum {} \; | cut -d" " -f1)" "$(cat "$c/old-digest")" 'Keeps exact old executable privately'
    if [[ "$variant" == stopped ]]; then
      check "$(cat "$c/order")" $'context\nbinary\nchecksums\nversion\nbackup\npublish' 'Initially stopped stays stopped, without health/start'
    else
      check "$(cat "$c/order")" $'context\nbinary\nchecksums\nversion\nbackup\nstop\npublish\nstart\nhealth' 'Stages and native backup precede stop; health precedes success'
      check "$(cat "$c/stop-marker")" 0:600:1 'Private obligation exists before stop'
    fi
    check "$(test -e "$c/operations/altay-update/restart-required" && printf present || printf absent)" absent 'Success retires restart obligation'
  else
    check "$(cat "$c/root/.altay")" "$(cat "$c/old-marker")" 'Failure/no-op retains old release marker'
    case "$variant" in
      context-*)
        check "$(grep -Ec '^(backup|stop|publish|start)$' "$c/order" || true)" \
          "$([[ "$variant" == context-drift-before-stop || "$variant" == context-link-drift-before-stop ]] && printf 1 || printf 0)" 'Unproven active context refuses before effects (except completed backup before later drift)'
        ;;
      start | health) altay_assert_published ;;
      missing-binary) ;;
      *) check "$(altay_digest "$c/local/bin/altay")" "$(cat "$c/old-digest")" 'Preactivation failure retains old executable' ;;
    esac
    if [[ "$variant" == no-update ]]; then check "$(cat "$c/order")" '' 'No-update has no context, backup, publication or restart'; fi
    case "$variant" in
      start | health | marker-write)
        check "$(test -f "$c/operations/altay-update/restart-required" && printf present || printf absent)" "$([[ "$variant" == marker-write ]] && printf absent || printf present)" 'Activation failures retain obligation'
        ;;
      backup)
        check "$(cat "$c/order")" $'context\nbinary\nchecksums\nversion\nbackup' 'Backup failure leaves running app untouched'
        ;;
      publication)
        check "$(cat "$c/order")" $'context\nbinary\nchecksums\nversion\nbackup\nstop\npublish\nstart\nhealth' 'Failed publication restores only verified original executable'
        ;;
    esac
  fi
  if [[ "$variant" == selected || "$variant" == force || "$variant" == stopped ]]; then
    check "$(grep -Fx -- "--property=WorkingDirectory=$c/etc/altay/operator" "$c/cli-properties" | head -1)" \
      "--property=WorkingDirectory=$c/etc/altay/operator" 'CLI gets actual working directory'
    check "$(grep -Fx -- "--property=EnvironmentFile=$c/etc/altay/environment" "$c/cli-properties" | head -1)" \
      "--property=EnvironmentFile=$c/etc/altay/environment" 'Systemd reads the service environment file'
    check "$(grep -F -- "--property=Environment=" "$c/cli-properties" | head -1)" \
      "--property=Environment=\"ALTAY_INSTALLATION=service\" \"ALTAY_CONFIG=$c/etc/altay/operator/settings file.toml\" \"UNRELATED_VALUE=space \\\"quote\\\" \\\\slash \$literal\"" 'Environment quoting is data, not shell evaluation'
    check "$(grep -Fx -- --property=UMask=0077 "$c/cli-properties" | head -1)" --property=UMask=0077 'D-Bus integer mask is converted to native octal'
    check "$(grep -c -- --property=RuntimeMaxSec=300 "$c/cli-properties" || true)" 0 'Production backup has no arbitrary duration cap'
    check "$(awk '/^invocation$/ {bounded=0} /^--property=RuntimeMaxSec=15$/ {bounded=1} /^health$/ {print bounded}' "$c/cli-properties" | sort -u)" \
      "$([[ "$variant" == stopped ]] && printf '' || printf 1)" 'Every health command is bounded, unlike native backup'
    check "$(awk '/^invocation$/ {bounded=0} /^--property=RuntimeMaxSec=/ {bounded=1} /^backup$/ {print bounded}' "$c/cli-properties" | sort -u)" \
      0 'Every native backup command remains uncapped'
  fi
  if [[ "$variant" == optional-absent ]]; then
    check "$(grep -Fx -- "--property=EnvironmentFile=-$c/etc/altay/operator/optional.env" "$c/cli-properties" | head -1)" \
      "--property=EnvironmentFile=-$c/etc/altay/operator/optional.env" 'Native optional EnvironmentFile flag survives context capture'
    check "$(test -e "$c/etc/altay/operator/optional.env" && printf present || printf absent)" absent 'Absent optional file permits successful update without creation'
  fi
}

runtime_hooks_retry_needed() {
  [[ "$variant" == start || "$variant" == health ]] || return 1
  sha256sum "$c/local/sbin/update" > "$c/frozen-update"
  : > "$c/requests"
  : > "$c/order"
}

runtime_hooks_retry_assert() {
  altay_assert_published
  check "$(grep -c '/releases/latest$' "$c/requests" || true)" 1 'Fresh retry resolves latest exactly once'
  check "$(grep '/releases/tags/' "$c/requests" || true)" 'https://api.github.com/repos/alexindigo/altay/releases/tags/v0.1.0' 'Fresh retry fetches the selected raw tag'
  check "$(cat "$c/root/.altay")" 0.1.0 'Fresh retry marks admitted release'
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/frozen-update")" 'Retry executes same frozen updater'
  check "$(cat "$c/recovery-state")" active 'Retry fulfills restart obligation'
  check "$(test -e "$c/operations/altay-update/restart-required" && printf present || printf absent)" absent 'Retry retires obligation only after health'
  check "$(altay_saved_state)" "$(cat "$c/saved-state")" 'Retry preserves operator state'
}

runtime_hooks_more_cases() {
  # A health failure follows attempted activation, unlike generic preactivation
  # recovery. Assert that contract directly rather than claiming old-runtime
  # recovery or rolling back a database after new code may have accepted writes.
  local status
  for mode in no yes; do
    variant=health role=update fault=health
    c="$work/$app-$mode-health"
    mkdir -p "$c/"{payload,external,root,state}
    : > "$c/services"
    runtime_hooks_setup
    runtime_hooks_prepare
    status=0
    runtime_hooks_invoke update health "$c/output" "$c/build.log" "$c/errors.log" || status=$?
    check "$status" 1 'Failed native health propagates'
    check "$(cat "$c/order")" $'context\nbinary\nchecksums\nversion\nbackup\nstop\npublish\nstart\nhealth' 'Health failure follows activation without rollback'
    check "$(cat "$c/state/altay")" normal 'Health failure retains framework pending'
    expected=1
    runtime_hooks_assert
    runtime_hooks_retry_needed
    status=0
    runtime_hooks_invoke update none "$c/retry-output" "$c/retry.log" "$c/retry-errors.log" || status=$?
    check "$status" 0 'Fresh frozen retry recovers failed health'
    check "$(test -e "$c/state/altay" && printf present || printf absent)" absent 'Health retry clears framework pending'
    runtime_hooks_retry_assert
  done
}

runtime_hooks_main "$@"
