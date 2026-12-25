#!/usr/bin/env bash
# The companion is checked after Invidious, and is redeployed when its binary is missing.
set -euo pipefail
systemd-detect-virt --vm --quiet || exit 1
: "${TMPDIR:?disk-backed TMPDIR required}"
case "$(findmnt -rn -T "$TMPDIR" -o FSTYPE)" in '' | tmpfs | ramfs) exit 65 ;; esac

ROOT=$(realpath "$(dirname "${BASH_SOURCE[0]}")/..")
work=$(mktemp -d "$TMPDIR/invidious-companion.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
export work STD=''
mkdir -p "$work/opt/invidious/src" "$work/opt/invidious-companion"
printf 'x' > "$work/opt/invidious/src/invidious.cr"
printf 'x' > "$work/opt/invidious-companion/invidious_companion"
chmod +x "$work/opt/invidious-companion/invidious_companion"
sed -n '/^function update_script() {/,/^}/p' "$ROOT/scripts/lxc/invidious.sh" |
  sed "s#/opt#$work/opt#g" > "$work/update.sh"

msg_info() { :; }
msg_ok() { :; }
msg_warn() { :; }
msg_error() { :; }
header_info() { :; }
check_container_storage() { :; }
check_container_resources() { :; }
uname() { echo x86_64; }
systemctl() { :; }
create_backup() { :; }
restore_backup() { :; }
make() { :; }
# Original narrow hook cases retain their controlled release subsystem. The
# cold cases below do not import these functions and use the actual owners.
# Invidious is current unless MAIN_DUE=1; the companion is due only when forced.
# shellcheck disable=SC2034  # the extracted hook reads CHECK_UPDATE_RELEASE
check_for_gh_release() {
  CHECK_UPDATE_RELEASE=''
  printf '%s:%s\n' "$1" "${UPDATE_FORCE:-}" >> "$work/checks.log"
  if [[ "$1" == Invidious && "${MAIN_DUE:-0}" == 1 ]]; then
    CHECK_UPDATE_RELEASE=v2.0.0
    return 0
  fi
  if [[ "$1" == "Invidious Companion" && "${UPDATE_FORCE:-}" == 1 ]]; then
    CHECK_UPDATE_RELEASE=companion-stable
    return 0
  fi
  return 1
}
fetch_and_deploy_gh_release() {
  printf '%s clean=%s force=%s\n' "$1" "${CLEAN_INSTALL:-}" "${FORCE_DEPLOY:-}" >> "$work/fetch.log"
}
_gh_deploy_archive_binary() {
  CLEAN_INSTALL=1 fetch_and_deploy_gh_release "$1" "$2" prebuild "$3" "${4%/*}" "$5"
}
export -f msg_info msg_ok msg_warn msg_error header_info check_container_storage \
  check_container_resources uname systemctl create_backup restore_backup make \
  check_for_gh_release fetch_and_deploy_gh_release _gh_deploy_archive_binary

run_update() {
  bash -c 'set -Eeuo pipefail; source "$1"; update_script' _ "$work/update.sh" > /dev/null
}

run_update
[[ "$(< "$work/checks.log")" == $'Invidious:\nInvidious Companion:0' ]]
[[ ! -e "$work/fetch.log" ]]
printf 'PASS companion is checked and left alone when Invidious and the companion are current\n'

rm -f "$work/checks.log"
rm -f "$work/opt/invidious-companion/invidious_companion"
run_update
[[ "$(< "$work/checks.log")" == $'Invidious:\nInvidious Companion:1' ]]
[[ "$(< "$work/fetch.log")" == "Invidious Companion clean=1 force=1" ]]
printf 'PASS missing companion binary forces its redeploy\n'

rm -f "$work/checks.log" "$work/fetch.log"
printf 'x' > "$work/opt/invidious-companion/invidious_companion"
chmod +x "$work/opt/invidious-companion/invidious_companion"
MAIN_DUE=1 run_update
[[ "$(< "$work/checks.log")" == $'Invidious:\nInvidious Companion:0' ]]
[[ "$(< "$work/fetch.log")" == "Invidious clean=1 force=" ]]
printf 'PASS companion check runs after a main update\n'

# Cold emitted updater: only network, compiler, UI and service effects are
# modeled. Checker/request/selection/deployment/backup/runner/EXIT stay real.
source "$ROOT/misc/bundle.func"
failures=0
check() {
  if [[ "$1" == "$2" ]]; then printf 'PASS %s\n' "$3"; else
    printf 'FAIL %s: expected <%s>, got <%s>\n' "$3" "$2" "$1" >&2
    failures=$((failures + 1))
  fi
}
prepare_release_case() {
  mkdir -p "$c/"{home,tmp,state,opt/invidious/src,opt/invidious/config,opt/invidious-companion,archive/main/src,archive/main/config,archive/companion}
  printf '2.0.0\n' > "$c/home/.invidious"
  printf 'companion-stable\n' > "$c/home/.invidiouscompanion"
  printf 'USER configuration\n' > "$c/opt/invidious/config/config.yml"
  printf 'USER companion data\n' > "$c/opt/invidious-companion/user-data"
  printf 'OLD main source\n' > "$c/opt/invidious/src/invidious.cr"
  printf '#!/usr/bin/env bash\nprintf "OLD companion\\n"\n' > "$c/opt/invidious-companion/invidious_companion"
  chmod +x "$c/opt/invidious-companion/invidious_companion"
  printf 'CURRENT_BRANCH = "old"\nCURRENT_COMMIT = "old"\nCURRENT_VERSION = "old"\nCURRENT_TAG = "old"\nASSET_COMMIT = "old"\n' > "$c/archive/main/src/invidious.cr"
  printf 'UPSTREAM default\n' > "$c/archive/main/config/config.yml"
  printf '#!/usr/bin/env bash\nprintf "NEW companion-stable\\n"\n' > "$c/archive/companion/invidious_companion"
  printf 'UPSTREAM companion default\n' > "$c/archive/companion/user-data"
  printf 'running\n' > "$c/invidious.service-state"
  printf 'running\n' > "$c/invidious-companion.service-state"
  case "$variant" in main-due | both-due | later-error-*) printf '1.0.0\n' > "$c/home/.invidious" ;; esac
  [[ "$variant" != both-due ]] || printf 'companion-old\n' > "$c/home/.invidiouscompanion"
  case "$variant" in missing | pinned-missing | companion-error-*) rm "$c/opt/invidious-companion/invidious_companion" ;; esac
  cp "$c/home/.invidious" "$c/main-marker-before"
  cp "$c/home/.invidiouscompanion" "$c/companion-marker-before"
  for log in checks selections events after; do : > "$c/$log"; done
  sed -n '/^function update_script() {/,/^}/p' "$ROOT/scripts/lxc/invidious.sh" |
    sed "s#/opt#$c/opt#g" > "$c/hook"
  (
    source "$c/hook"
    APP=Invidious NSAPP=invidious REPO_BASE=https://fixture.invalid var_lxc_tmpdir="$c/tmp" \
      _write_bundle update update_script "$ROOT/misc" --script-id invidious -- --requirements 0 0 -- 'source "$CASE_DIR/models.sh"' 'run_update_script'
  ) | sed -e "s|/var/lib/scripts-underground/update-pending|$c/state|g" \
    -e "s|/var/lib/scripts-underground/maintenance-locks|$c/locks|g" > "$c/update"
  cat > "$c/models.sh" << 'MODELS'
c=$CASE_DIR
header_info() { :; }
check_container_storage() { :; }
ensure_dependencies() { :; }
sleep() { :; }
uname() { printf 'x86_64\n'; }
getent() { [[ "$*" == 'hosts api.github.com' ]] || return 97; printf '127.0.0.1 api.github.com\n'; }
msg_info() {
  if [[ "$1" == 'Checking for update: '* ]]; then
    printf '%s:%s\n' "${1#Checking for update: }" "${UPDATE_FORCE:-}" >> "$c/checks"
  fi
}
msg_ok() {
  case "$1" in 'Update available: '* | 'No update available: '*)
    printf '%s|%s|%s\n' "${CHECK_UPDATE_RELEASE:-}" "${UPDATE_FORCE:-}" "${var_appversion:-}" >> "$c/selections" ;;
  esac
}
msg_warn() { :; }
msg_error() { printf '%s\n' "$*" >&2; }
record_after() {
  printf 'force=%s pin=%s selected=%s\n' "${UPDATE_FORCE:-}" "${var_appversion:-}" "${CHECK_UPDATE_RELEASE:-}" >> "$c/after"
}
# Observe terminal scope through the existing owner's external cleanup/log seams,
# without replacing its trap, status translation or pending handling.
cleanup_lxc() { record_after; }
ensure_log_on_host() { record_after; }
systemctl() {
  printf 'service %s\n' "$*" >> "$c/events"
  local action=$1 service
  shift
  case "$action" in stop | start) ;; *) return 97 ;; esac
  for service in "$@"; do printf '%s\n' "$action" > "$c/$service.service-state"; done
}
make() {
  printf 'build %s\n' "$CHECK_UPDATE_RELEASE" >> "$c/events"
  grep -Fx 'CURRENT_VERSION = "2.0.0"' src/invidious.cr > "$c/build-version"
}
curl() {
  local url=${!#} out='' component tag count=0
  while (($#)); do
    case "$1" in -o) out=$2; shift ;; esac
    shift
  done
  [[ -n "$out" ]] || return 97
  case "$url" in
    https://api.github.com/repos/iv-org/invidious/releases/*) component=main; tag=v2.0.0 ;;
    https://api.github.com/repos/iv-org/invidious-companion/releases/*) component=companion; tag=companion-stable ;;
    *) return 97 ;;
  esac
  printf 'metadata %s force=%s pin=%s\n' "$url" "${UPDATE_FORCE:-}" "${var_appversion:-}" >> "$c/events"
  if [[ "$FAULT" == "$component-"* ]]; then
    printf '{"tag_name":' > "$out"
    printf 200
    return "${FAULT#*-}"
  fi
  case "$url" in
    */latest)
      [[ ! -f "$c/$component-latest-count" ]] || count=$(< "$c/$component-latest-count")
      printf '%s\n' "$((count + 1))" > "$c/$component-latest-count"
      [[ "$count" == 0 ]] || tag=v9.9.9
      ;;
    */tags/"$tag") ;;
    *) return 97 ;;
  esac
  command jq -cn --arg tag "$tag" --arg component "$component" \
    '{tag_name:$tag,draft:false,prerelease:false,assets:(if $component=="companion" then [{browser_download_url:("https://github.com/iv-org/invidious-companion/releases/download/"+$tag+"/invidious_companion-x86_64-unknown-linux-gnu.tar.gz")}] else [] end)}' > "$out" || return $?
  printf 200
}
curl_download() {
  printf 'download %s clean=%s force=%s pin=%s\n' "$2" "${CLEAN_INSTALL:-}" "${FORCE_DEPLOY:-}" "${var_appversion:-}" >> "$c/events"
  case "$2" in
    https://github.com/iv-org/invidious/archive/refs/tags/v2.0.0.tar.gz) command tar -czf "$1" -C "$c/archive" main ;;
    https://github.com/iv-org/invidious-companion/releases/download/companion-stable/invidious_companion-x86_64-unknown-linux-gnu.tar.gz) command tar -czf "$1" -C "$c/archive" companion ;;
    *) return 97 ;;
  esac
}
MODELS
  sha256sum "$c/update" "$c/models.sh" > "$c/frozen.sha256"
}
run_release_case() {
  rc=0
  timeout --signal=TERM --kill-after=5 60 env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin \
    HOME="$c/home" TMPDIR="$c/tmp" CASE_DIR="$c" FAULT="$fault" VERBOSE="$mode" \
    var_appversion="$pin" CHECK_UPDATE_RELEASE=stale BACKUP_DIR="$c/backup" \
    BUILD_LOG="$c/build.log" DEBUG_LOGFILE="$c/error.log" \
    bash "$c/update" > "$c/output" 2>&1 || rc=$?
}
assert_release_files() {
  check "$(cat "$c/opt/invidious/config/config.yml")" 'USER configuration' "$label saved main config retained"
  check "$(cat "$c/opt/invidious-companion/user-data")" 'USER companion data' "$label companion data never replaced by archive defaults"
  local frozen_status=0
  sha256sum -c "$c/frozen.sha256" > /dev/null || frozen_status=$?
  check "$frozen_status" 0 "$label updater and models stay frozen"
}
for mode in no yes; do
  for variant in current missing main-due both-due pinned-missing main-error-{17,22} companion-error-{17,22} later-error-{17,22}; do
    c="$work/$mode-$variant" label="invidious/$mode/$variant" fault=none pin=''
    expected=0 main_due=0 companion_due=0 companion_force=0
    case "$variant" in
      main-error-*)
        fault="main-${variant##*-}"
        expected=${variant##*-}
        ;;
      companion-error-* | later-error-*)
        fault="companion-${variant##*-}"
        expected=${variant##*-}
        ;;
    esac
    case "$variant" in main-due | both-due | later-error-*) main_due=1 ;; esac
    case "$variant" in missing | pinned-missing | companion-error-*) companion_force=1 ;; esac
    case "$variant" in missing | both-due | pinned-missing) companion_due=1 ;; esac
    [[ "$variant" != pinned-missing ]] || pin=v2.0.0
    prepare_release_case
    run_release_case
    check "$rc" "$expected" "$label exact cold updater status"
    expected_checks=$'Invidious:\nInvidious Companion:'"$companion_force"
    [[ "$fault" != main-* ]] || expected_checks='Invidious:'
    check "$(cat "$c/checks")" "$expected_checks" "$label ordered checks and scoped force input"
    assert_release_files
    if [[ "$expected" != 0 ]]; then
      check "$(cat "$c/state/invidious" 2> /dev/null || true)" normal "$label error retains real pending flag"
      check "$(cat "$c/after")" "force= pin=$pin selected=" "$label failed checker clears selection and restores input scope"
      check "$(grep -c '^service start' "$c/events" || true)" 0 "$label no service start after checker failure"
      check "$(grep -c '^download .*invidious-companion/' "$c/events" || true)" 0 "$label no companion deployment after lookup failure"
      failed_repo=invidious
      [[ "$fault" != companion-* ]] || failed_repo=invidious-companion
      check "$(grep -c "^metadata https://api.github.com/repos/iv-org/$failed_repo/releases/latest " "$c/events" || true)" 3 "$label actual request owner exhausts failed transport attempts"
      check "$(cat "$c/home/.invidiouscompanion")" "$(cat "$c/companion-marker-before")" "$label companion marker not advanced"
      if [[ "$main_due" == 0 ]]; then
        check "$(grep -Ec '^(download|build|service) ' "$c/events" || true)" 0 "$label lookup failure precedes all mutation"
        check "$(cat "$c/opt/invidious/src/invidious.cr")" 'OLD main source' "$label main bytes unchanged"
        check "$(cat "$c/home/.invidious")" "$(cat "$c/main-marker-before")" "$label main marker unchanged"
        check "$(cat "$c/invidious.service-state" "$c/invidious-companion.service-state")" $'running\nrunning' "$label prior service state unchanged"
      else
        check "$(grep -c '^build v2.0.0$' "$c/events" || true)" 1 "$label earlier successful main build retained"
        check "$(cat "$c/invidious.service-state" "$c/invidious-companion.service-state")" $'stop\nstop' "$label deferred restart not reached after companion error"
      fi
      if [[ "$fault" == main-* ]]; then
        check "$(grep -c 'metadata .*invidious-companion/' "$c/events" || true)" 0 "$label primary error prevents later component request"
        check "$("$c/opt/invidious-companion/invidious_companion")" 'OLD companion' "$label prior companion executable unchanged"
      elif [[ "$companion_force" == 1 ]]; then
        check "$(test ! -e "$c/opt/invidious-companion/invidious_companion" && printf absent || printf present)" absent "$label failed missing-binary repair does not publish"
      else
        check "$("$c/opt/invidious-companion/invidious_companion")" 'OLD companion' "$label later checker failure retains companion executable"
      fi
      # Fresh process, same frozen command and pending state; only external
      # provider failure is repaired. Pending must force both current components.
      for log in checks selections events after; do : > "$c/$log"; done
      rm -f "$c/main-latest-count" "$c/companion-latest-count"
      fault=none
      run_release_case
      label="$label/retry"
      check "$rc" 0 "$label succeeds through existing pending owner"
      check "$(cat "$c/checks")" $'Invidious:1\nInvidious Companion:1' "$label pending forces both checker inputs"
      check "$(cat "$c/after")" 'force=1 pin= selected=companion-stable' "$label scoped companion force preserves runner force"
      main_due=1 companion_due=1
      assert_release_files
    else
      selection=''
      [[ "$companion_due" != 1 ]] || selection=companion-stable
      check "$(cat "$c/after")" "force= pin=$pin selected=$selection" "$label scoped force and pin do not leak"
    fi
    check "$(test ! -e "$c/state/invidious" && printf cleared || printf retained)" cleared "$label successful result retires real pending"
    check "$(grep -c '^download .*iv-org/invidious/' "$c/events" || true)" "$main_due" "$label only due main source is deployed"
    check "$(grep -c '^download .*iv-org/invidious-companion/' "$c/events" || true)" "$companion_due" "$label only due companion is deployed"
    if [[ "$main_due" == 1 ]]; then
      check "$(cat "$c/home/.invidious")" 2.0.0 "$label selected main version reaches marker"
      check "$(cat "$c/build-version")" 'CURRENT_VERSION = "2.0.0"' "$label selected source version reaches compiler"
      check "$(grep -c '^build v2.0.0$' "$c/events" || true)" 1 "$label raw main selection reaches build"
    fi
    if [[ "$companion_due" == 1 ]]; then
      check "$("$c/opt/invidious-companion/invidious_companion")" 'NEW companion-stable' "$label actual published executable consumes selected raw release"
      check "$(cat "$c/home/.invidiouscompanion")" companion-stable "$label word-tag marker retains raw spelling"
    else
      check "$("$c/opt/invidious-companion/invidious_companion")" 'OLD companion' "$label current companion executable retained"
      check "$(cat "$c/home/.invidiouscompanion")" "$(cat "$c/companion-marker-before")" "$label current companion marker retained"
    fi
    if [[ "$main_due$companion_due" == 00 ]]; then
      check "$(grep -Ec '^(download|build|service) ' "$c/events" || true)" 0 "$label genuine no-op performs no deployment or service work"
      check "$(cat "$c/selections")" $'||\n|0|' "$label both no-op checkers clear stale selection"
      check "$(cat "$c/opt/invidious/src/invidious.cr")" 'OLD main source' "$label no-op retains main source"
      check "$(cat "$c/home/.invidious")" "$(cat "$c/main-marker-before")" "$label no-op retains main marker"
      check "$(cat "$c/invidious.service-state" "$c/invidious-companion.service-state")" $'running\nrunning' "$label no-op retains prior service state"
    fi
    order_status=0
    python3 - "$c/events" "$main_due" "$companion_due" << 'PY' || order_status=$?
import pathlib,sys
rows=pathlib.Path(sys.argv[1]).read_text().splitlines()
companion_check=next(i for i,row in enumerate(rows) if row.startswith('metadata ') and '/invidious-companion/releases/latest ' in row)
if sys.argv[2]=='1':
    assert rows.index('build v2.0.0') < companion_check
    assert rows[-1]=='service start invidious invidious-companion'
if sys.argv[3]=='1':
    download=next(i for i,row in enumerate(rows) if row.startswith('download ') and '/invidious-companion/' in row)
    assert companion_check < download < len(rows)-1
    assert rows[download-1].startswith('metadata https://api.github.com/repos/iv-org/invidious-companion/releases/tags/companion-stable ')
assert not any('v9.9.9' in row for row in rows),rows
PY
    check "$order_status" 0 "$label request/build/deployment/start order and no moving-latest substitution"
  done
done
printf '%s failure(s); actual cold updater/release/pending owners; external effects modeled\n' "$failures"
[[ "$failures" == 0 ]]
