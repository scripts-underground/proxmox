#!/usr/bin/env bash
# Run as root in the test VM. Project the fixed command and framework state
# paths into a disk fixture; use the real library producer and cold runner.
set -euo pipefail
systemd-detect-virt --vm --quiet || exit 1
[[ $EUID == 0 ]] || {
  printf 'Run this receiving-side test as root in the test VM.\n' >&2
  exit 1
}
: "${TMPDIR:?provide a disk-backed temporary directory}"
case "$(realpath -e "$TMPDIR")" in /tmp | /tmp/*) exit 1 ;; esac
case "$(findmnt -rn -T "$TMPDIR" -o FSTYPE)" in '' | tmpfs | ramfs) exit 1 ;; esac
ROOT=$(realpath "$(dirname "${BASH_SOURCE[0]}")/..")

if [[ ${1:-} == --child ]]; then
  fault=$2 style=$3
  source "$CASE_ROOT/bundle.func"
  source "$CASE_ROOT/repo/misc/core.func"
  APP='Publisher Probe' NSAPP=publisher REPO_BASE="file://$CASE_ROOT/repo"
  LXC_SCRIPT_ID=ambient LXC_REQUIRED_CPU=99 LXC_REQUIRED_RAM=999999
  var_lxc_tmpdir="$CASE_ROOT/receiver scratch"
  var_lxc_public='literal $value with spaces'
  export PRIVATE_PASSWORD=not-for-frozen-context
  update_script() {
    # Prevent package/cache work on the test VM, but retain the real EXIT owner.
    cleanup_lxc() { printf 'cleanup\n' >> "$CASE_ROOT/events"; }
    [[ "$APP/$NSAPP/$LXC_SCRIPT_ID/$LXC_REQUIRED_CPU/$LXC_REQUIRED_RAM" == 'Publisher Probe/publisher/source-probe/2/128' ]] || return 81
    [[ "$TMPDIR" == "$CASE_ROOT/receiver scratch" && "$var_lxc_public" == 'literal $value with spaces' ]] || return 82
    printf 'pending=%s force=%s\n' "$(< "$CASE_ROOT/pending/publisher")" "${FORCE_DEPLOY:-0}" >> "$CASE_ROOT/events"
    (app_maintenance_acquire "$NSAPP") || return $?
    [[ ${COLD_FAIL:-no} != yes ]] || return 57
    printf 'deployed\n' >> "$CASE_ROOT/events"
  }
  curl() {
    local rc=0
    local -a args=("$@")
    printf 'fetch\n' >> "$CASE_ROOT/events"
    if [[ ($fault == fetch || $fault == pending-publication) && "${args[*]}" == */misc/tools.func* ]]; then
      printf 'partial bytes\n' > "${!#}"
      return 42
    fi
    if [[ $fault == borrow && ! -e "$CASE_ROOT/contention" ]]; then
      bash -c 'source "$CASE_ROOT/repo/misc/core.func"; app_maintenance_acquire publisher' > /dev/null 2>&1 || rc=$?
      printf '%s\n' "$rc" > "$CASE_ROOT/contention"
    fi
    command curl "$@"
  }
  cat() {
    [[ $fault != emit || ${1-} != */tools.func ]] || return 47
    command cat "$@"
  }
  mkdir() {
    [[ $fault != parent || "${!#}" != "$CASE_ROOT/sbin" ]] || return 56
    command mkdir "$@"
  }
  chmod() {
    [[ $fault != mode || "${!#}" != "$CASE_ROOT/sbin/"* ]] || return 54
    command chmod "$@"
  }
  ln() {
    [[ $fault != alias-create ]] || return 53
    command ln "$@"
  }
  mv() {
    [[ $fault != rename && $fault != rename-no-alias ]] || return 55
    command mv "$@"
  }
  args=(update_script --script-id source-probe -- --requirements 2 128 --)
  case "$fault" in
    empty) _bundle_contents() { :; } ;;
    syntax) printf '\nif\n' >> "$CASE_ROOT/repo/misc/tools.func" ;;
    source) args[2]=../wrong.sh ;;
    requirements) args[6]=128MiB ;;
    options) args+=(--clean) ;;
    tmpctx) var_lxc_tmpdir="$CASE_ROOT/../wrong" ;;
    tmpctx-link) command ln -s "$TMPDIR" "$var_lxc_tmpdir" ;;
    no-hook) unset -f update_script ;;
    borrow) app_maintenance_acquire publisher ;;
    wrong-owner) app_maintenance_acquire other-app ;;
    pending-publication)
      source "$CASE_ROOT/repo/misc/error_handler.func"
      # Exercise the real pending/EXIT owners; this isolated source hook does
      # not initialize the interactive diagnostics and host-install recovery.
      trap on_exit EXIT
      LXC_REQUIRED_CPU=2 LXC_REQUIRED_RAM=128
      update_script() {
        if [[ $style == conditional ]]; then
          publish_lxc_update_bundle "${args[@]}" || return $?
        else
          publish_lxc_update_bundle "${args[@]}"
        fi
        printf 'unexpected source work\n' >> "$CASE_ROOT/events"
      }
      run_update_script
      ;;
  esac
  if [[ $style == conditional ]]; then
    if publish_lxc_update_bundle "${args[@]}"; then exit 0; else exit $?; fi
  fi
  publish_lxc_update_bundle "${args[@]}"
  printf 'returned success\n'
  exit 0
fi

work=$(mktemp -d "$TMPDIR/lxc-publication.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
source "$ROOT/misc/bundle.func"
inventory=$(_framework_library_inventory lxc)
failures=0 checks=0
check() {
  checks=$((checks + 1))
  if [[ "$1" != "$2" ]]; then
    printf 'FAIL %s: expected <%s>, got <%s>\n' "$3" "$2" "$1" >&2
    failures=$((failures + 1))
  fi
}
snapshot() { stat -c '%i:%a:%F' "$1" 2> /dev/null || printf 'absent'; }
for style in plain conditional; do
  for spec in fetch:42 emit:47 empty:1 syntax:2 mode:54 alias:69 alias-newline:69 alias-create:53 rename:55 rename-no-alias:55 parent:56 source:65 requirements:65 options:65 tmpctx:65 tmpctx-link:65 no-hook:65 wrong-owner:70 pending-publication:42 success:0 borrow:0 missing-alias:0; do
    fault=${spec%:*} expected=${spec#*:}
    c="$work/$style-$fault"
    mkdir -p "$c/sbin" "$c/bin" "$c/repo/misc" "$c/home" "$c/scratch"
    export CASE_ROOT="$c"
    # Already owned disk fixture is the trusted prefix for the real lock walk.
    # This avoids using the VM's live maintenance namespace or projecting flock.
    while read -r lib _; do
      cp "$ROOT/misc/$lib" "$c/repo/misc/"
    done <<< "$inventory"
    sed -i -e 's|/var/lib/scripts-underground/maintenance-locks|${CASE_ROOT}/locks|g' \
      -e 's|/var/lib/scripts-underground/update-pending|${CASE_ROOT}/pending|g' \
      -e "s|_am_dir=''|_am_dir=\$CASE_ROOT|" \
      -e 's|_am_remaining=${_am_root#/}|_am_remaining=${_am_root#"$CASE_ROOT"/}|' \
      "$c/repo/misc/core.func"
    sed -e 's|/usr/local/sbin/update|${CASE_ROOT}/sbin/update|g' \
      -e 's|/usr/bin/update|${CASE_ROOT}/bin/update|g' "$ROOT/misc/bundle.func" > "$c/bundle.func"
    printf '#!/bin/bash\nprintf "legacy command\\n"\n' > "$c/sbin/update"
    chmod 0700 "$c/sbin/update"
    cp "$c/sbin/update" "$c/legacy"
    case $fault in
      alias) ln -s /foreign/update "$c/bin/update" ;;
      alias-newline) ln -s "$c/sbin/update"$'\n' "$c/bin/update" ;;
      alias-create | rename-no-alias | missing-alias) ;;
      *) ln -s "$c/sbin/update" "$c/bin/update" ;;
    esac
    old=$(snapshot "$c/sbin/update")
    alias=$(snapshot "$c/bin/update")
    rc=0
    TMPDIR="$c/scratch" bash "$0" --child "$fault" "$style" > "$c/output" 2>&1 || rc=$?
    before=$failures
    check "$rc" "$expected" "$style/$fault exact return"
    check "$(find "$c/sbin" "$c/scratch" -type f ! -name update -print)" '' "$style/$fault no abandoned stage files"
    if [[ -d "$c/receiver scratch" && ! -L "$c/receiver scratch" ]]; then
      check "$(find "$c/receiver scratch" -mindepth 1 -print)" '' "$style/$fault no abandoned framework cache"
    fi
    if [[ $expected != 0 ]]; then
      check "$(cmp -s "$c/legacy" "$c/sbin/update" && printf unchanged)" unchanged "$style/$fault previous bytes"
      check "$(snapshot "$c/sbin/update")" "$old" "$style/$fault previous inode/mode"
      check "$(snapshot "$c/bin/update")" "$alias" "$style/$fault previous alias"
      if [[ $alias != absent && $fault != alias && $fault != alias-newline ]]; then
        check "$("$c/bin/update")" 'legacy command' "$style/$fault previous alias still runs"
      fi
      if [[ $fault == pending-publication ]]; then
        check "$(cat "$c/pending/publisher" 2> /dev/null || true)" normal "$style/$fault source failure remains pending"
        check "$(grep -c '^unexpected source work$' "$c/events" || true)" 0 "$style/$fault source failure stops app work"
      fi
    else
      check "$(stat -c %a "$c/sbin/update")" 700 "$style/$fault executable mode"
      check "$(readlink "$c/bin/update")" "$c/sbin/update" "$style/$fault canonical alias"
      [[ $fault == missing-alias ]] || check "$(snapshot "$c/bin/update")" "$alias" "$style/$fault retains owned alias inode"
      check "$(tail -n 1 "$c/sbin/update")" 'run_update_script "$@"' "$style/$fault normal runner footer"
      check "$(grep -c 'not-for-frozen-context\|^declare -- _APP_MAINTENANCE_' "$c/sbin/update" || true)" 0 "$style/$fault no private context or owner state"
      if [[ $fault == borrow ]]; then
        check "$(cat "$c/contention")" 75 "$style/$fault source owner covers actual fetch"
      fi
      if [[ $fault == success && $rc == 0 ]]; then
        bash -n "$c/sbin/update"
        mv "$c/repo" "$c/offline-repo"
        : > "$c/events"
        cold=(env -i PATH="$PATH" HOME="$c/home" TMPDIR="$c/scratch" CASE_ROOT="$c" LOCAL_IP=10.20.30.40 BUILD_LOG="$c/active.log" DEBUG_LOGFILE="$c/error.log" PHS_SILENT=1)
        for invocation in bad fail retry clean; do
          args=() wanted=0 cold_fail=no
          case $invocation in
            bad) args=(--invalid) wanted=65 ;;
            fail) cold_fail=yes wanted=57 ;;
            clean) args=(--clean) ;;
          esac
          rc=0
          timeout -k 3 20 "${cold[@]}" COLD_FAIL="$cold_fail" "$c/bin/update" "${args[@]}" >> "$c/output" 2>&1 || rc=$?
          check "$rc" "$wanted" "$style/offline $invocation exact status"
          if [[ $invocation == fail ]]; then
            check "$(cat "$c/pending/publisher" 2> /dev/null || true)" normal "$style/offline failed hook remains pending"
            check "$(cat "$c/events")" 'pending=normal force=0' "$style/offline failure does not deploy or clean"
          else
            check "$(snapshot "$c/pending/publisher")" absent "$style/offline $invocation leaves no pending"
          fi
        done
        check "$(cat "$c/events")" $'pending=normal force=0\npending=normal force=1\ndeployed\ncleanup\npending=clean force=1\ndeployed\ncleanup' "$style/offline real force/retry and cleanup"
      fi
    fi
    if ((failures > before)); then tail -n 8 "$c/output" >&2; fi
  done
done
printf '%s checks; %s failure(s)\n' "$checks" "$failures"
[[ $failures == 0 ]]
