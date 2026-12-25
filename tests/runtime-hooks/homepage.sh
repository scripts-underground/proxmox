#!/usr/bin/env bash
# Real selected metadata and live keep ownership, with controlled I/O faults.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/release-outcomes.sh"
app=homepage
release_components=(homepage)
release_repos=(gethomepage/homepage)
release_providers=(gh)
release_tags=(v2.0.0)
release_assets=(source.tar.gz)
release_formats=(tarball)

homepage_full_variants() {
  local profile scenario
  variants=()
  for profile in ordinary symlink; do
    for scenario in selected pinned no-update checker17 checker22 transfer publication metadata-publication \
      tag-mismatch timestamp-missing timestamp-null timestamp-number timestamp-empty metadata-array metadata-parse parse-io normalize cleanup; do
      variants+=("$profile-$scenario")
    done
  done
}
homepage_full_variants

runtime_hooks_variant() {
  homepage_scenario=${variant#*-}
  case "$homepage_scenario" in selected | pinned | no-update) ;; *) fault=$homepage_scenario ;; esac
}
runtime_hooks_expected() {
  case "$fault" in
    checker17) expected=17 ;;
    checker22) expected=22 ;;
    transfer | transfer-cleanup) expected=250 ;;
    publication | metadata-publication) expected=252 ;;
    tag-mismatch | timestamp-* | metadata-array | metadata-parse | parse-cleanup) expected=4 ;;
    parse-io) expected=42 ;;
    normalize | normalize-cleanup) expected=43 ;;
    cleanup) expected=48 ;;
    allocate) expected=49 ;;
  esac
}

# This observes the objects, not a copied projection of the preserved state.
# Symlinks are recorded without traversal; the explicit external target has its
# own recursive record. atime is excluded because reads legitimately change it.
homepage_state_manifest() {
  python3 - "$1" << 'PY'
from pathlib import Path
import hashlib
import json
import os
import stat
import sys


def homepage_state_manifest(root):
    root = Path(root)
    records = []

    def visit(path):
        name = path.relative_to(root).as_posix()
        try:
            info = path.lstat()
        except FileNotFoundError:
            records.append([name, 'absent'])
            return
        record = [name, info.st_dev, info.st_ino, info.st_mode, info.st_uid,
                  info.st_gid, info.st_nlink, info.st_mtime_ns, info.st_ctime_ns]
        if stat.S_ISLNK(info.st_mode):
            record.append(os.readlink(path))
        elif stat.S_ISREG(info.st_mode):
            record.append(hashlib.sha256(path.read_bytes()).hexdigest())
        elif not stat.S_ISDIR(info.st_mode):
            raise ValueError(f'Unexpected fixture object: {name}')
        records.append(record)
        if stat.S_ISDIR(info.st_mode):
            for child in sorted(path.iterdir()):
                visit(child)

    for name in ('opt/homepage/.env', 'opt/homepage/config',
                 'opt/homepage/public/images', 'opt/homepage/public/icons',
                 'external/homepage-config', 'opt/homepage.env',
                 'opt/homepage_config_backup', 'opt/homepage_images_backup',
                 'opt/homepage_icons_backup', 'opt/homepage/homepage.env'):
        visit(root / name)
    print(json.dumps(records, separators=(',', ':')))


if __name__ == '__main__':
    homepage_state_manifest(sys.argv[1])
PY
}

homepage_curl() {
  local destination='' argument previous='' body
  for argument in "$@"; do
    [[ "$previous" != -o ]] || destination=$argument
    previous=$argument
  done
  release_outcomes_curl "$@" || return $?
  [[ -n "$destination" ]] || return 65
  # Completed provider response: a second latest has different tag AND time.
  body=$(command jq -c --arg selected "${release_tags[0]}" --arg published "$(cat "$c/published")" \
    '.published_at = (if .tag_name == $selected then $published else "2030-01-01T00:00:00Z" end)' "$destination") || return $?
  builtin printf '%s\n' "$body" > "$destination"
}

# Only primitive output at the deployer's selected-json write is corrupted.
# The actual selector/deployer and the helper's native jq remain responsible.
homepage_printf() {
  if [[ "${FUNCNAME[2]:-}" == fetch_and_deploy_gh_release && -n "${metadata_out:-}" &&
    "${1:-}" == '%s\n' && "${2:-}" == \{* ]]; then
    case "$APP_FAULT" in
      metadata-publication)
        builtin printf 'metadata-publication44\n' >> "$c/faults"
        return 44
        ;;
      tag-mismatch | timestamp-* | metadata-array | metadata-parse | parse-cleanup)
        builtin printf 'metadata-%s\n' "$APP_FAULT" >> "$c/faults"
        case "$APP_FAULT" in
          tag-mismatch) command jq -c '.tag_name="v8.0.0"' <<< "$2" ;;
          timestamp-missing) command jq -c 'del(.published_at)' <<< "$2" ;;
          timestamp-null) command jq -c '.published_at=null' <<< "$2" ;;
          timestamp-number) command jq -c '.published_at=123' <<< "$2" ;;
          timestamp-empty) command jq -c '.published_at=""' <<< "$2" ;;
          metadata-array) builtin printf '[]\n' ;;
          metadata-parse | parse-cleanup) builtin printf '{' ;;
        esac
        return
        ;;
    esac
  fi
  if [[ "${FUNCNAME[2]:-}" == _gh_version_from_tag && "${FUNCNAME[3]:-}" == homepage_deploy_selected_release ]]; then
    case "$APP_FAULT" in normalize | normalize-cleanup)
      builtin printf 'normalize43\n' >> "$c/faults"
      return 43
      ;;
    esac
  fi
  builtin printf "$@"
}

homepage_focused_helper() {
  local helper_version=stale helper_published=stale helper_status=0
  # The real nested definition already exists when update_script calls its
  # header. This isolated conditional tests the helper's checked operations;
  # ordinary full-hook cases keep their original call/return boundary below.
  if homepage_deploy_selected_release "${release_tags[0]}" helper_version helper_published; then
    helper_status=0
  else
    helper_status=$?
  fi
  printf '%s\n%s\n' "$helper_version" "$helper_published" > "$c/helper-outputs"
  printf '%s\n' "$helper_status" > "$c/helper-status"
  exit "$helper_status"
}

runtime_hooks_model() {
  release_outcomes_model
  release_tags[0]=$(cat "$c/app-tag")
  var_appversion=$(cat "$c/app-pin")
  local log
  # Each invocation has separate outcome assertions; no first-attempt effects
  # are repaired or removed. Reset only observation logs for the next attempt.
  for log in services builds requests downloads events faults metadata-stages; do : > "$c/$log"; done
  curl() { homepage_curl "$@"; }
  printf() { homepage_printf "$@"; }
  header_info() {
    [[ ! -f "$c/helper-focus" ]] || homepage_focused_helper
  }
  setup_nodejs() { printf 'node %s %s\n' "$NODE_VERSION" "$NODE_MODULE" >> "$c/preparation"; }
  curl_download() {
    case "$APP_FAULT" in transfer | transfer-cleanup)
      printf '%s\n' "$2" >> "$c/downloads"
      printf 'partial archive\n' > "$1"
      printf 'transfer17\n' >> "$c/faults"
      return 17
      ;;
    esac
    release_outcomes_download "$@"
  }
  cp() {
    if [[ "$APP_FAULT" == publication && "${FUNCNAME[1]:-}" == _deploy_replace_contents && "${1:-}" == -a ]]; then
      printf 'publication41\n' >> "$c/faults"
      return 41
    fi
    command cp "$@"
  }
  jq() {
    if [[ "$APP_FAULT" == parse-io && "${FUNCNAME[1]:-}" == homepage_deploy_selected_release ]]; then
      printf 'parse-io42\n' >> "$c/faults"
      return 42
    fi
    command jq "$@"
  }
  mktemp() {
    local allocated
    if [[ "${FUNCNAME[1]:-}" == _tools_stage_dir && "${!#}" == "$TMPDIR/homepage-release.XXXXXXXX" ]]; then
      if [[ "$APP_FAULT" == allocate ]]; then
        printf 'allocate49\n' >> "$c/faults"
        return 49
      fi
      allocated=$(command mktemp "$@") || return $?
      printf '%s\n' "$allocated" >> "$c/metadata-stages"
      printf '%s\n' "$allocated"
      return
    fi
    command mktemp "$@"
  }
  rm() {
    if [[ "${FUNCNAME[1]:-}" == _deploy_remove_owned_trees && "${!#}" == "$TMPDIR"/homepage-release.* ]]; then
      case "$APP_FAULT" in cleanup | *-cleanup)
        printf 'cleanup48\n' >> "$c/faults"
        printf '%s\n' "${!#}" > "$c/retained-stage"
        return 48
        ;;
      esac
    fi
    command rm "$@"
  }
  pnpm() {
    printf '%s|%s\n' "$*" "$(cat source-tag)" >> "$c/builds"
    case "$*" in
      install | 'update --no-save caniuse-lite') ;;
      build)
        [[ ! -e "$(tail -n 1 "$c/metadata-stages")" ]] || return 66
        mkdir -p .next
        printf '%s\n' "$(cat source-tag)" "$NEXT_PUBLIC_VERSION" "$NEXT_PUBLIC_BUILDTIME" \
          "$NEXT_PUBLIC_REVISION" "$NEXT_TELEMETRY_DISABLED" > .next/fixture-build
        homepage_state_manifest "$c" > .next/fixture-state
        ;;
      *) return 65 ;;
    esac
  }
  systemctl() {
    printf '%s\n' "$*" >> "$c/services"
    case "$*" in
      'stop homepage') ;;
      'start homepage')
        cat /opt/homepage/.next/fixture-build > "$c/started-consumer"
        cat /opt/homepage/.next/fixture-state > "$c/compiled-state"
        homepage_state_manifest "$c" > "$c/started-state"
        ;;
      *) return 65 ;;
    esac
  }
}

runtime_hooks_setup() {
  release_tags[0]=v2.0.0
  [[ "$homepage_scenario" != pinned ]] || release_tags[0]=v1.8.0
  release_outcomes_setup
  [[ "$homepage_scenario" != no-update ]] || printf '%s\n' "${release_tags[0]#v}" > "$c/home/.homepage"
  printf '%s\n' "${release_tags[0]}" > "$c/app-tag"
  printf '2026-12-01T12:34:56+05:30\n' > "$c/published"
  : > "$c/app-pin"
  [[ "$homepage_scenario" != pinned ]] || printf '%s\n' "${release_tags[0]}" > "$c/app-pin"
  [[ "$variant" != helper-* ]] || : > "$c/helper-focus"
  local log path
  for log in services builds preparation metadata-stages; do : > "$c/$log"; done
  mkdir -p "$c/opt/homepage/"{config/nested,public/images/nested,public/icons/nested} "$c/external/homepage-config/nested"
  printf 'HOMEPAGE_ALLOWED_HOSTS=operator.example\n' > "$c/opt/homepage/.env"
  for path in config public/images public/icons; do
    printf 'operator %s\n' "$path" > "$c/opt/homepage/$path/nested/retained"
    chmod 0750 "$c/opt/homepage/$path" "$c/opt/homepage/$path/nested"
    chmod 0640 "$c/opt/homepage/$path/nested/retained"
  done
  printf 'external operator configuration\n' > "$c/external/homepage-config/nested/retained"
  if [[ "$variant" == symlink-* ]]; then
    command rm -rf -- "$c/opt/homepage/config"
    ln -s "$c/external/homepage-config" "$c/opt/homepage/config"
  fi
  chmod 0600 "$c/opt/homepage/.env"
  printf 'legacy environment recovery\n' > "$c/opt/homepage.env"
  for path in config images icons; do
    mkdir -p "$c/opt/homepage_${path}_backup/nested"
    printf 'legacy %s recovery\n' "$path" > "$c/opt/homepage_${path}_backup/nested/retained"
  done
  printf 'installed source\n' > "$c/opt/homepage/source-tag"
  printf 'homepage %s\n' "${release_tags[0]}" > "$c/payloads/homepage/source-tag"
  mkdir -p "$c/payloads/homepage/"{config/nested,public/images/nested,public/icons/nested}
  printf 'INCOMING=default\n' > "$c/payloads/homepage/.env"
  for path in config public/images public/icons; do
    printf 'incoming %s default\n' "$path" > "$c/payloads/homepage/$path/nested/retained"
    printf 'incoming new entry\n' > "$c/payloads/homepage/$path/new-default"
  done
  printf 'new public source\n' > "$c/payloads/homepage/public/source.css"
  command cp "$c/home/.homepage" "$c/marker-before"
  homepage_state_manifest "$c" > "$c/state-before"
}

homepage_state_assert() {
  check "$(homepage_state_manifest "$c")" "$(cat "$c/state-before")" "$app/$mode/$variant recursive state/link identity/metadata and legacy backups retained"
  check "$(test -e "$c/opt/homepage_config_backup/config" && printf nested || printf absent)" absent "$app/$mode/$variant no nested retry config backup"
  check "$(test -e "$c/opt/homepage/homepage.env" && printf mistaken || printf absent)" absent "$app/$mode/$variant no misnamed environment restoration"
}
homepage_selected_assert() {
  local output=$1 tag=${release_tags[0]}
  homepage_state_assert
  check "$(cat "$c/opt/homepage/source-tag")" "homepage $tag" "$app/$mode/$variant selected source bytes"
  check "$(cat "$c/started-consumer")" "$(printf 'homepage %s\nv%s\n%s\nsource\n1' "$tag" "${tag#v}" "$(cat "$c/published")")" "$app/$mode/$variant pnpm and service consume selected source/version/literal published_at"
  check "$(cat "$c/compiled-state")" "$(cat "$c/state-before")" "$app/$mode/$variant compiler sees retained live state"
  check "$(cat "$c/started-state")" "$(cat "$c/state-before")" "$app/$mode/$variant service sees retained live state"
  check "$(cat "$c/home/.homepage")" "${tag#v}" "$app/$mode/$variant marker describes selected source"
  check "$(cat "$c/downloads")" "https://github.com/gethomepage/homepage/archive/refs/tags/$tag.tar.gz" "$app/$mode/$variant exact selected archive once per invocation"
  check "$(cat "$c/attempt-latest")" "$([[ -s "$c/app-pin" ]] || printf homepage)" "$app/$mode/$variant no redundant latest metadata request"
  check "$(cat "$c/builds")" "$(printf 'install|homepage %s\nupdate --no-save caniuse-lite|homepage %s\nbuild|homepage %s' "$tag" "$tag" "$tag")" "$app/$mode/$variant original pnpm sequence"
  check "$(cat "$c/services")" "$(printf 'stop homepage\nstart homepage')" "$app/$mode/$variant stop build start sequence"
  check "$(grep -c 'Updated successfully!' "$output" || true)" 1 "$app/$mode/$variant completion after selected build"
  check "$(test -e "$(tail -n 1 "$c/metadata-stages")" && printf retained || printf removed)" removed "$app/$mode/$variant metadata stage closed before outputs"
}
homepage_failure_assert() {
  local output=$1 source='installed source' marker
  marker=$(cat "$c/marker-before")
  homepage_state_assert
  case "$fault" in
    metadata-publication) source="homepage ${release_tags[0]}" ;;
    tag-mismatch | timestamp-* | metadata-array | metadata-parse | parse-io | normalize | cleanup | parse-cleanup | normalize-cleanup)
      source="homepage ${release_tags[0]}" marker=${release_tags[0]#v}
      ;;
  esac
  check "$(cat "$c/opt/homepage/source-tag")" "$source" "$app/$mode/$variant actual deployment boundary before failure"
  check "$(cat "$c/home/.homepage")" "$marker" "$app/$mode/$variant marker reflects reached deployment boundary"
  check "$(stat -c %s "$c/builds")" 0 "$app/$mode/$variant helper failure cannot invoke pnpm"
  check "$(grep -cE '^(start|restart)' "$c/services" || true)" 0 "$app/$mode/$variant failure cannot start service"
  check "$(grep -cE 'Updated Homepage|Updated successfully!' "$output" || true)" 0 "$app/$mode/$variant no successful build/completion output"
  check "$(cat "$c/state/$pending_key")" normal "$app/$mode/$variant exact helper/checker failure retains pending"
  case "$fault" in
    cleanup | *-cleanup)
      local stage
      stage=$(cat "$c/retained-stage")
      check "$(test -d "$stage" && printf retained || printf missing)" retained "$app/$mode/$variant failed cleanup retains exact metadata stage"
      # The error handler also replays the log, where the same message is tagged.
      check "$(grep -F "retained at $stage" "$output" | grep -cvF '] [ERROR] ' || true)" 1 "$app/$mode/$variant reports recovery path"
      check "$(grep -cxF cleanup48 "$c/faults" || true)" 1 "$app/$mode/$variant actual owned-tree cleanup reaches failed rm"
      sha256sum "$stage/release.json" > "$c/retained-metadata-before-retry"
      ;;
    *)
      if [[ -s "$c/metadata-stages" ]]; then
        check "$(test -e "$(tail -n 1 "$c/metadata-stages")" && printf retained || printf removed)" removed "$app/$mode/$variant helper removes its own metadata stage"
      fi
      ;;
  esac
}
runtime_hooks_assert() {
  if [[ "$expected" != 0 ]]; then
    homepage_failure_assert "$c/output"
    case "$fault" in checker17 | checker22)
      check "$(stat -c %s "$c/services")" 0 "$app/$mode/$variant checker error prevents service stop"
      check "$(stat -c %s "$c/downloads")" 0 "$app/$mode/$variant checker error prevents deployment"
      ;;
    *) check "$(cat "$c/services")" 'stop homepage' "$app/$mode/$variant helper failure leaves service stopped without claiming recovery" ;;
    esac
  elif [[ "$homepage_scenario" == no-update ]]; then
    homepage_state_assert
    check "$(cat "$c/opt/homepage/source-tag")" 'installed source' "$app/$mode/$variant no-update leaves source unchanged"
    local log
    for log in downloads services builds metadata-stages; do check "$(stat -c %s "$c/$log")" 0 "$app/$mode/$variant no-update has no $log effects"; done
  else
    homepage_selected_assert "$c/output"
  fi
  sha256sum "$c/local/sbin/update" > "$c/updater-before-retry"
}
runtime_hooks_retry_assert() {
  homepage_selected_assert "$c/retry-output"
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/updater-before-retry")" "$app/$mode/$variant fresh retry uses identical frozen updater"
  check "$(grep -c 'redoing it' "$c/retry-output" || true)" 1 "$app/$mode/$variant fresh retry consumes real pending"
  if [[ -f "$c/retained-stage" ]]; then
    check "$(sha256sum "$(cat "$c/retained-stage")/release.json")" "$(cat "$c/retained-metadata-before-retry")" "$app/$mode/$variant retry does not sweep prior recovery metadata"
  fi
}

homepage_helper_case() {
  variant="helper-$1" c="$work/homepage-$mode-helper-$1" role=update fault=none
  runtime_hooks_variant
  mkdir -p "$c/"{opt,local/bin,cache,state,home,etc/systemd/system,payload,external,root}
  runtime_hooks_setup
  runtime_hooks_prepare
  rc=0 expected=0
  runtime_hooks_invoke update "$fault" "$c/output" "$c/build.log" "$c/errors.log" || rc=$?
  runtime_hooks_expected
  check "$rc" "$expected" "$app/$mode/$variant conditional real helper exact status"
  check "$(cat "$c/helper-status")" "$expected" "$app/$mode/$variant observed helper return"
  homepage_state_assert
  if [[ "$expected" == 0 ]]; then
    check "$(cat "$c/helper-outputs")" "$(printf '%s\n%s' "${release_tags[0]#v}" "$(cat "$c/published")")" "$app/$mode/$variant outputs publish only completed selected metadata"
    check "$(cat "$c/opt/homepage/source-tag")" "homepage ${release_tags[0]}" "$app/$mode/$variant helper deployed the selected source"
    check "$(cat "$c/home/.homepage")" "${release_tags[0]#v}" "$app/$mode/$variant helper deployment published matching marker"
    check "$(test -f "$c/state/$pending_key" && printf present || printf absent)" absent "$app/$mode/$variant success retires pending"
    check "$(test -e "$(tail -n 1 "$c/metadata-stages")" && printf retained || printf removed)" removed "$app/$mode/$variant success closes metadata stage"
  else
    check "$(stat -c %s "$c/helper-outputs")" 2 "$app/$mode/$variant both poisoned outputs cleared on failure"
    homepage_failure_assert "$c/output"
  fi
  check "$(stat -c %s "$c/services")" 0 "$app/$mode/$variant focused helper never runs outer services"
  check "$(stat -c %s "$c/builds")" 0 "$app/$mode/$variant focused helper never runs outer compiler"
  check "$(stat -c %s "$c/attempt-latest")" 0 "$app/$mode/$variant explicit helper selection never resolves latest"
}
runtime_hooks_more_cases() {
  local scenario
  for mode in no yes; do
    for scenario in selected tag-mismatch timestamp-missing timestamp-null timestamp-number timestamp-empty \
      metadata-array metadata-parse parse-io normalize cleanup transfer publication metadata-publication allocate \
      parse-cleanup normalize-cleanup transfer-cleanup; do
      homepage_helper_case "$scenario"
    done
  done
}
runtime_hooks_main "$@"
