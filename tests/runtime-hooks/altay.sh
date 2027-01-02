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
  unsupported selected no-update force stopped failed ancestor-symlink nested-links optional-absent directory-content
  checker download sums-download missing-sums duplicate-sums missing-entry duplicate-entry
  malformed-entry mismatch version selected-tag backup publication state-query
  running-active running-activating running-deactivating running-reloading
  state-unknown state-empty state-live-inactive state-live-failed state-missing-pid state-bad-pid state-duplicate
  context-query context-reload context-reload-query context-root context-network context-exec context-user context-missing
  context-capture context-required-file context-incomplete freeze-environment
  custom-user alternate-group unsafe-backups backup-owner backup-file backup-symlink unsafe-parent missing-binary missing-unit missing-state)
hook_paths=(/var/lib/altay app-state /var/backups/altay backups
  /usr/local/bin/altay local/bin/altay /var/lib/scripts-underground operations)

runtime_hooks_variant() {
  case "$variant" in fresh-* | unsupported) role=install ;; esac
  case "$variant" in
    fresh* | selected | no-update | force | stopped | failed | ancestor-symlink | nested-links | optional-absent | custom-user | alternate-group | unsupported | missing-* | unsafe-parent) ;;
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
    context-query | context-reload-query | context-capture | state-query) expected=54 ;;
    unsupported | context-* | running-* | state-* | external-*) expected=65 ;;
    checker) expected=17 ;;
    sums-download) expected=22 ;;
    missing-sums | duplicate-sums | missing-entry | duplicate-entry | malformed-entry | mismatch | version | selected-tag) expected=250 ;;
    backup) expected=51 ;;
    publication | unsafe-parent | unsafe-backups | backup-owner | backup-file | backup-symlink) expected=252 ;;
    missing-binary | missing-unit | missing-state) expected=1 ;;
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
      case "$APP_FAULT" in
        external-before-backup) printf 'active\n' > "$c/recovery-state" ;;
        directory-content) printf 'unrelated sibling\n' > "$c/etc/altay/operator/unrelated" ;;
        freeze-environment) printf 'ALTAY_HTTP_PORT=9999\n' > "$c/etc/altay/environment" ;;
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

runtime_hooks_model() {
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
  install() {
    local argument mapped=()
    for argument in "$@"; do
      if [[ "$argument" == altay ]]; then mapped+=(105); else mapped+=("$argument"); fi
    done
    command install "${mapped[@]}"
  }
  busctl() {
    printf 'context\n' >> "$c/order"
    [[ "$APP_FAULT" != context-query ]] || return 54
    cat "$c/context.json"
  }
  mv() {
    if [[ "$#" == 4 && "$3" == /usr/local/bin/.asset-file.* && "$4" == /usr/local/bin/altay ]]; then
      printf 'publish\n' >> "$c/order"
      [[ "$APP_FAULT" != publication ]] || return 54
    fi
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
      [[ "$APP_FAULT" != context-capture ]] || return 54
      [[ "$APP_FAULT" != context-required-file ]] || return 65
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
        [[ "$APP_FAULT" != external-before-publication ]] || printf 'active\n' > "$c/recovery-state"
        ;;
      health)
        [[ " $* " == *' --property=RuntimeMaxSec=15 '* ]] || return 64
        printf 'health\n' >> "$c/order"
        ;;
      *) return 64 ;;
    esac
  }
  systemctl() {
    case "$1" in
      show)
        case "$2" in
          --property=NeedDaemonReload)
            [[ "$APP_FAULT" != context-reload-query ]] || return 54
            if [[ "$APP_FAULT" == context-reload ]]; then printf yes; else printf no; fi
            ;;
          --property=JoinsNamespaceOf) ;;
          --property=ActiveState)
            printf 'query\n' >> "$c/state-checks"
            [[ "$APP_FAULT" != state-query ]] || return 54
            local state pid=0
            state=$(cat "$c/recovery-state")
            [[ "$state" != active ]] || pid=12
            case "$APP_FAULT" in
              running-*)
                state=${APP_FAULT#running-}
                # Refuse a transition even before a live MainPID exists.
                [[ "$state" == active ]] || pid=0
                ;;
              state-unknown) state=unknown ;;
              state-empty) state='' ;;
              state-live-inactive)
                state=inactive
                pid=12
                ;;
              state-live-failed)
                state=failed
                pid=12
                ;;
              state-missing-pid)
                printf 'ActiveState=inactive\n'
                return
                ;;
              state-bad-pid) pid=garbage ;;
              state-duplicate) printf 'ActiveState=inactive\n' ;;
            esac
            printf 'MainPID=%s\nActiveState=%s\n' "$pid" "$state"
            ;;
          *) return 64 ;;
        esac
        return
        ;;
      stop | start | restart)
        printf '%s\n' "$1" >> "$c/order"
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
    [[ "$variant" != freeze-environment || "$path" != "$c/etc/altay/environment" ]] || continue
    stat -c '%a %u:%g %i %n' "$path"
    sha256sum "$path"
  done
}

runtime_hooks_setup() {
  local arch=amd64 version=0.1.0 initial=inactive config="$c/etc/altay/operator/settings file.toml"
  case "$variant" in fresh-arm64) arch=arm64 ;; unsupported) arch=i386 ;; version | fresh-version) version=9.0.0 ;; esac
  case "$variant" in no-update | running-active) initial=active ;; esac
  for log in requests downloads order cli-properties install-pin state-checks; do : > "$c/$log"; done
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
  printf 'data = "%s/app-state/selected"\n' "$c" > "$config"
  printf 'ALTAY_HTTP_PORT=8097\n' > "$c/etc/altay/environment"
  printf 'private database with operator values\n' > "$c/app-state/selected/altay.sqlite"
  printf 'operator certificate\n' > "$c/etc/altay/certificate.pem"
  chmod 0600 "$c/app-state/selected/altay.sqlite"
  printf '#!/bin/sh\nprintf "altay fixture-old\\n"\n' > "$c/local/bin/altay"
  chmod 0755 "$c/local/bin/altay"
  altay_digest "$c/local/bin/altay" > "$c/old-digest"
  stat -c '%a %u:%g %i' "$c/local/bin/altay" > "$c/old-metadata"
  # Same-release failure/retry must use framework pending, not a restart marker.
  case "$variant" in no-update | force | backup | publication) printf '0.1.0\n' ;; *) printf 'fixture-old\n' ;; esac > "$c/root/.altay"
  command cp "$c/root/.altay" "$c/old-marker"
  case "$variant" in force | backup | publication) printf interrupted > "$c/state/altay" ;; esac
  case "$variant" in
    ancestor-symlink | nested-links)
      mkdir "$c/etc/altay/operator/old-a"
      command cp "$config" "$c/etc/altay/operator/old-a/settings file.toml"
      ln -s old-a "$c/etc/altay/operator/current"
      config="$c/etc/altay/operator/current/settings file.toml"
      if [[ "$variant" == nested-links ]]; then
        ln -s current "$c/etc/altay/operator/nested link"
        ln -s '../nested link/settings file.toml' "$c/etc/altay/operator/old-a/indirect.toml"
        config="$c/etc/altay/operator/old-a/indirect.toml"
      fi
      ;;
    missing-binary) mv "$c/local/bin/altay" "$c/absent-binary" ;;
    missing-unit) mv "$c/etc/systemd/system/altay.service" "$c/absent-unit" ;;
    missing-state) mv "$c/app-state" "$c/absent-state" ;;
    unsafe-parent) chmod 0777 "$c/operations" ;;
    unsafe-backups) chmod 0755 "$c/backups" ;;
    backup-owner) command chown 106:105 "$c/backups" ;;
    backup-file)
      rmdir "$c/backups"
      printf 'not a directory\n' > "$c/backups"
      command chown 105:105 "$c/backups"
      chmod 0700 "$c/backups"
      ;;
    backup-symlink)
      mv "$c/backups" "$c/old-backups"
      ln -s "$c/old-backups" "$c/backups"
      ;;
  esac
  stat -c '%d:%i:%F:%u:%g:%a:%h' "$c/backups" > "$c/backup-root-metadata"
  printf '%s\0' ALTAY_INSTALLATION=service "ALTAY_CONFIG=$config" \
    ALTAY_HTTP_PORT=8097 "TMPDIR=$c/tmp" 'UNRELATED_VALUE=space "quote" \slash $literal' > "$c/probe.env"
  case "$variant" in
    context-incomplete) printf incomplete >> "$c/probe.env" ;;
    context-required-file) rm "$c/etc/altay/environment" ;;
  esac
  jq -n --arg c "$c" --arg config "$config" --arg fault "$variant" '
    {type: "a{sv}", data: [{
      User: (if $fault == "context-user" then "root" elif $fault == "custom-user" then "alternate" else "altay" end),
      Group: (if $fault == "custom-user" or $fault == "alternate-group" then "alternate" else "altay" end), WorkingDirectory: ($c + "/etc/altay/operator"),
      Environment: ["ALTAY_INSTALLATION=service", ("ALTAY_CONFIG=" + $config),
                    "UNRELATED_VALUE=space \"quote\" \\slash $literal"],
      EnvironmentFiles: ([[($c + "/etc/altay/environment"), false]] +
        (if $fault == "optional-absent" then [[($c + "/etc/altay/operator/optional.env"), true]] else [] end)),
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
  [[ "$variant" != failed ]] || printf 'failed\n' > "$c/recovery-state"
}

altay_assert_published() {
  check "$(altay_digest "$c/local/bin/altay")" "$(altay_digest "$c/payload/consumer")" 'Publishes exact verified bytes'
  check "$(stat -c '%a %u:%g' "$c/local/bin/altay")" '755 0:0' 'Executable stays root-owned'
}

altay_assert_guidance() {
  local command presence
  for command in 'systemctl stop altay' 'stop altay; update;' 'systemctl start altay'; do
    if grep -Fq "$command" "$c/output"; then presence=present; else presence=absent; fi
    check "$presence" present "Refusal explains $command"
  done
}

runtime_hooks_assert() {
  check "$(find "$c/tmp" -maxdepth 1 -type d -name 'altay.*')" '' 'Owned stage is removed'
  if [[ "$role" == install ]]; then
    if [[ "$expected" != 0 ]]; then
      check "$(find "$c/local/bin" -name altay)" '' 'Rejected install has no executable'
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
  check "$(altay_saved_state)" "$(cat "$c/saved-state")" 'Preserves all config/unit/certificate/data bytes and metadata, excluding injected admin edit'
  check "$(grep -Ec '^(stop|start|restart|health)$' "$c/order" || true)" 0 'Updater never stops, starts, restarts or probes live health'
  local final=inactive
  case "$variant" in no-update | running-active | external-*) final=active ;; failed) final=failed ;; esac
  check "$(cat "$c/recovery-state")" "$final" 'No updater lifecycle effect, including an independent admin start'
  if [[ "$expected" == 0 && "$variant" != no-update ]]; then
    altay_assert_published
    check "$(cat "$c/root/.altay")" 0.1.0 'Successful update advances marker'
    check "$(cat "$c/downloads")" $'https://fixture.invalid/v0.1.0/altay-linux-x86_64\nhttps://fixture.invalid/v0.1.0/SHA256SUMS' 'Deploys checked release without resolving latest again'
    local backup root="$c/backups" uid=105 gid=105
    [[ "$variant" != custom-user ]] || {
      root="$c/backups-106"
      uid=106
      gid=106
    }
    [[ "$variant" != alternate-group ]] || gid=106
    backup=$(find "$root" -name home.sqlite)
    check "$(stat -c '%a:%u:%g' "$root")" "700:$uid:$uid" 'Private root is traversable by selected service UID/GID'
    check "$(stat -c '%a:%u:%g' "$c/backups")" 700:105:105 'Original backups root stays private and unchanged'
    check "$(stat -c '%a:%u:%g' "$(dirname "$backup")")" "700:$uid:$gid" 'New backup directory uses selected service UID/GID'
    if [[ "$variant" == alternate-group ]]; then
      check "$(stat -c '%d:%i:%F:%u:%g:%a:%h' "$c/backups" | cut -d: -f1-6)" \
        "$(cut -d: -f1-6 "$c/backup-root-metadata")" 'Same UID with new Group preserves existing root identity and permissions'
      check "$(grep -Fx -- --property=Group=alternate "$c/cli-properties" | head -1)" \
        --property=Group=alternate 'Backup uses the changed service Group'
    fi
    check "$(cat "$backup")" "$(cat "$c/app-state/selected/altay.sqlite")" 'Native backup consumes selected database'
    check "$(find "$c/operations/altay-update" -name executable -exec sha256sum {} \; | cut -d" " -f1)" "$(cat "$c/old-digest")" 'Keeps exact old executable privately'
    check "$(cat "$c/order")" $'context\nbinary\nchecksums\nversion\nbackup\npublish' 'Stopped update stages and backs up before publishing without activation'
    check "$(wc -l < "$c/state-checks")" 3 'Same stopped-state owner admits entry, backup and publication'
    check "$(grep -Fc 'Altay is still stopped' "$c/output")" 1 'Success states that manual start remains necessary'
    check "$(grep -Fc 'systemctl start altay' "$c/output")" 1 'Success explains manual start and health/journal checks'
  else
    check "$(cat "$c/root/.altay")" "$(cat "$c/old-marker")" 'Failure/no-op retains old release marker'
    [[ "$variant" == missing-binary ]] ||
      check "$(altay_digest "$c/local/bin/altay")" "$(cat "$c/old-digest")" 'Failed update retains old executable'
    case "$variant" in
      running-* | state-*)
        check "$(cat "$c/order")" '' 'State refusal precedes payload, context, backup and publication'
        check "$(cat "$c/downloads")" '' 'State refusal downloads no payload'
        altay_assert_guidance
        ;;
      external-*)
        check "$(grep -c '^publish$' "$c/order" || true)" 0 'Independent activation prevents publication'
        check "$(grep -c '^backup$' "$c/order" || true)" "$([[ "$variant" == external-before-backup ]] && echo 0 || echo 1)" 'Independent activation refuses at next maintenance boundary'
        altay_assert_guidance
        ;;
      no-update) check "$(cat "$c/order")" '' 'Running no-update has no context, backup, publication or lifecycle effect' ;;
      backup) check "$(cat "$c/order")" $'context\nbinary\nchecksums\nversion\nbackup' 'Backup failure leaves service stopped' ;;
      publication)
        check "$(cat "$c/order")" $'context\nbinary\nchecksums\nversion\nbackup\npublish' 'Publication failure leaves service stopped and recovery retained'
        check "$(find "$c/operations/altay-update" -name executable -exec sha256sum {} \; | cut -d" " -f1)" "$(cat "$c/old-digest")" 'Failed publication retains exact recovery executable'
        check "$(cat "$(find "$c/backups" -name home.sqlite)")" "$(cat "$c/app-state/selected/altay.sqlite")" 'Failed publication retains native backup'
        ;;
      context-*) check "$(grep -Ec '^(binary|backup|publish)$' "$c/order" || true)" 0 'Unsupported context refuses before payload and mutations' ;;
    esac
    case "$variant" in
      unsafe-backups | backup-owner | backup-file | backup-symlink)
        check "$(stat -c '%d:%i:%F:%u:%g:%a:%h' "$c/backups")" \
          "$(cat "$c/backup-root-metadata")" 'Unsafe backup root is refused without metadata repair'
        check "$(grep -Ec '^(backup|publish)$' "$c/order" || true)" 0 'Unsafe backup root refuses before backup or publication'
        ;;
    esac
  fi
  case "$variant" in
    selected | force | stopped | freeze-environment)
      check "$(grep -Fx -- "--property=WorkingDirectory=$c/etc/altay/operator" "$c/cli-properties" | head -1)" \
        "--property=WorkingDirectory=$c/etc/altay/operator" 'CLI gets intended working directory'
      check "$(grep -Fx -- "--property=EnvironmentFile=$c/etc/altay/environment" "$c/cli-properties" | head -1)" \
        "--property=EnvironmentFile=$c/etc/altay/environment" 'Systemd reads service environment file'
      check "$(grep -F -- "--property=Environment=" "$c/cli-properties" | head -1)" \
        "--property=Environment=\"ALTAY_INSTALLATION=service\" \"ALTAY_CONFIG=$c/etc/altay/operator/settings file.toml\" \"UNRELATED_VALUE=space \\\"quote\\\" \\\\slash \$literal\"" 'Environment quoting is data, not shell evaluation'
      check "$(grep -Fx -- --property=UMask=0077 "$c/cli-properties" | head -1)" --property=UMask=0077 'D-Bus integer mask is converted to native octal'
      check "$(grep -c -- --property=RuntimeMaxSec= "$c/cli-properties" || true)" 0 'Native backup remains uncapped'
      check "$(grep -Fc -- '"ALTAY_HTTP_PORT=8097"' "$c/cli-properties")" 1 'Backup consumes frozen environment, not a second envfile read'
      check "$(grep -c '^--property=EnvironmentFile=' "$c/cli-properties")" 1 'Only capture reads mutable EnvironmentFiles'
      ;;
  esac
  if [[ "$variant" == optional-absent ]]; then
    check "$(grep -Fx -- "--property=EnvironmentFile=-$c/etc/altay/operator/optional.env" "$c/cli-properties" | head -1)" \
      "--property=EnvironmentFile=-$c/etc/altay/operator/optional.env" 'Native optional EnvironmentFile flag survives context capture'
    check "$(test -e "$c/etc/altay/operator/optional.env" && printf present || printf absent)" absent 'Absent optional file permits update without creation'
  fi
}

runtime_hooks_retry_needed() {
  [[ "$variant" == backup || "$variant" == publication ]] || return 1
  sha256sum "$c/local/sbin/update" > "$c/frozen-update"
  : > "$c/requests"
  : > "$c/order"
}

runtime_hooks_retry_assert() {
  altay_assert_published
  check "$(grep -c '/releases/latest$' "$c/requests" || true)" 1 'Fresh retry resolves latest exactly once'
  check "$(grep '/releases/tags/' "$c/requests" || true)" 'https://api.github.com/repos/alexindigo/altay/releases/tags/v0.1.0' 'Pending forces same-release retry'
  check "$(cat "$c/root/.altay")" 0.1.0 'Fresh retry marks admitted release'
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/frozen-update")" 'Retry executes same frozen updater'
  check "$(cat "$c/recovery-state")" inactive 'Retry leaves service stopped for user'
  check "$(cat "$c/order")" $'context\nbinary\nchecksums\nversion\nbackup\npublish' 'Retry never controls service lifecycle'
  check "$(altay_saved_state)" "$(cat "$c/saved-state")" 'Retry preserves operator state'
}

runtime_hooks_more_cases() {
  # The shared failure observer assumes no independent administrator. Exercise
  # external activation here without changing that observer or inventing a lock.
  local status
  for mode in no yes; do
    for variant in external-before-backup external-before-publication; do
      role=update fault=$variant
      c="$work/$app-$mode-$variant"
      mkdir -p "$c/"{payload,external,root,state}
      : > "$c/services"
      runtime_hooks_setup
      runtime_hooks_prepare
      status=0
      runtime_hooks_invoke update "$fault" "$c/output" "$c/build.log" "$c/errors.log" || status=$?
      expected=65
      check "$status" "$expected" 'Independent activation refuses maintenance'
      check "$(cat "$c/state/altay")" normal 'Refusal retains framework pending'
      runtime_hooks_assert
    done
  done
}

runtime_hooks_main "$@"
