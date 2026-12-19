#!/usr/bin/env bash
# The install bootstrap must not replace already inlined framework/error handlers.
# Network responses model the actual deployed baseline; cache/state paths in the
# core subject are mapped to a disk fixture. The bootstrap itself is unmodified.
set -euo pipefail
systemd-detect-virt --vm --quiet || exit 1
: "${TMPDIR:?provide a disk-backed temporary directory}"
case "$(realpath -e "$TMPDIR")" in /tmp | /tmp/*) exit 1 ;; esac
case "$(findmnt -rn -T "$TMPDIR" -o FSTYPE)" in '' | tmpfs | ramfs) exit 1 ;; esac
ROOT=$(realpath "$(dirname "${BASH_SOURCE[0]}")/..")
if [[ "${1:-}" == --child ]]; then
  source "$FIXTURE/core.func"
  source "$ROOT/misc/error_handler.func"
  get_lxc_ip() { :; }
  curl() {
    printf '%s\n' "${!#}" >> "$FIXTURE/fetches"
    case "${!#}" in
      */core.func) cat "$FIXTURE/old-core.func" ;;
      */error_handler.func) cat "$FIXTURE/old-error.func" ;;
      *) return 97 ;;
    esac
  }
  source "$ROOT/misc/install.func"
  stop_spinner() { :; }
  msg_info() { printf 'cleanup\n' >> "$FIXTURE/events"; }
  msg_ok() { :; }
  msg_warn() { :; }
  apt-get() { :; }
  pip() { :; }
  uv() { :; }
  npm() { :; }
  yarn() { :; }
  pnpm() { :; }
  go() { :; }
  cargo() { :; }
  gem() { :; }
  composer() { :; }
  update_script() { exit 0; }
  export LXC_REQUIRED_CPU=0 LXC_REQUIRED_RAM=0
  run_update_script
fi
work=$(mktemp -d "$TMPDIR/maintenance-bundle-bootstrap.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/home/.cache/pip" "$work/tmp" "$work/vartmp" "$work/state"
printf 'cached\n' > "$work/home/.cache/pip/proof"
: > "$work/fetches"
: > "$work/events"
git -C "$ROOT" show 59149630ec9f1805295f1d01f43ba5cbafe4b77a:misc/core.func > "$work/old-core.func"
git -C "$ROOT" show 59149630ec9f1805295f1d01f43ba5cbafe4b77a:misc/error_handler.func > "$work/old-error.func"
sed -e 's|/var/lib/scripts-underground/update-pending|${FIXTURE}/state|g' \
  -e 's|/var/lib/scripts-underground/maintenance-locks|${FIXTURE}/maintenance-locks|g' \
  -e 's|/var/tmp|${FIXTURE}/vartmp|g' -e 's|/tmp|${FIXTURE}/tmp|g' -e 's|/root|${FIXTURE}/home|g' \
  "$ROOT/misc/core.func" > "$work/core.func"
rc=0
timeout --signal=TERM --kill-after=5s 25s env -i PATH="$PATH" FIXTURE="$work" \
  TMPDIR="$work/tmp" HOME="$work/home" BUILD_LOG="$work/active.log" DEBUG_LOGFILE="$work/error.log" \
  NSAPP=bootstrap-probe APP=BootstrapProbe DEV_MODE_KEEP=true REPO_BASE=https://fixture.invalid \
  bash "$0" --child > "$work/output" 2>&1 || rc=$?
failures=0
check() {
  if [[ "$1" == "$2" ]]; then printf 'PASS %s\n' "$3"; else
    printf 'FAIL %s: expected <%s>, got <%s>\n' "$3" "$2" "$1" >&2
    failures=$((failures + 1))
  fi
}
check "$rc" 0 'actual update hook success exits zero after install bootstrap'
[[ "$rc" == 0 ]] || cat "$work/output" >&2
check "$(wc -l < "$work/fetches")" 0 'inlined core/error APIs require no remote framework fetch'
check "$(grep -c '^cleanup$' "$work/events" || true)" 1 'actual inlined EXIT handler owns success-exit cleanup once'
check "$(test -e "$work/home/.cache/pip/proof" && printf present || printf absent)" absent 'consumer observes cache cleanup after the real install bootstrap'
check "$(test -e "$work/state/bootstrap-probe" && printf present || printf absent)" absent 'actual success clears its owned pending flag'

receiving_environment_case() (
  source "$ROOT/misc/bundle.func"
  local mode=$1 status=0 caller_path="$PATH"
  case "$mode" in
    preserve-absent) unset HOME USER LOGNAME ;;
    preserve-empty) export HOME='' USER='' LOGNAME='' ;;
    preserve-explicit) export HOME="$work/home" USER=operator LOGNAME=maintainer ;;
    reject-unknown | reject-extra | reject-case)
      unset HOME USER LOGNAME
      case "$mode" in
        reject-unknown) _bundle_execution_environment --unknown || status=$? ;;
        reject-extra) _bundle_execution_environment --preserve-path extra || status=$? ;;
        reject-case)
          shopt -s nocasematch
          _bundle_execution_environment --PRESERVE-PATH || status=$?
          ;;
      esac
      printf '%s|%s|%s|%s|%s' "$status" "$PATH" "${HOME-unset}" "${USER-unset}" "${LOGNAME-unset}"
      return
      ;;
    readonly-path)
      unset HOME USER LOGNAME
      readonly PATH
      _bundle_execution_environment || status=$?
      printf '%s|%s|%s' "$status" "$PATH" "${HOME-unset}"
      return
      ;;
  esac
  _bundle_execution_environment --preserve-path || return $?
  [[ "$PATH" == "$caller_path" ]] || return 1
  bash -c 'printf "%s|%s|%s|%s" "$PATH" "$HOME" "$USER" "$LOGNAME"'
)

for mode in preserve-absent preserve-empty; do
  check "$(receiving_environment_case "$mode")" "$PATH|/root|root|root" "receiving environment $mode exports root defaults with exact PATH"
done
check "$(receiving_environment_case preserve-explicit)" "$PATH|$work/home|operator|maintainer" 'receiving environment preserves explicit identity and PATH'
for mode in reject-unknown reject-extra reject-case; do
  check "$(receiving_environment_case "$mode")" "65|$PATH|unset|unset|unset" "receiving environment $mode rejects before changing context"
done
check "$(receiving_environment_case readonly-path 2> "$work/readonly-path.log")" "1|$PATH|unset" 'receiving environment stops before identity export on a PATH export failure'
printf '%s failure(s); filesystem literals mapped, remote baseline response modeled\n' "$failures"
[[ "$failures" == 0 ]]
