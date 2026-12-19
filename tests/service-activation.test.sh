#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
if [[ "${1:-}" == case ]]; then
  _INSTALL_DEFER_BOOTSTRAP=1
  # shellcheck source=/dev/null
  source "$ROOT/misc/install.func"
  variant=$2 mode=$3
  snapshot=0
  exe=/opt/test-app

  # Model only the bounded external inputs. Each helper and callback dispatch
  # runs as written in the inlined library.
  timeout() {
    shift 2
    case "$1" in
      systemctl)
        [[ "$variant" != query-failed ]] || return 17
        [[ "$variant" != query-one ]] || return 1
        local load=loaded active=active sub=running pid=100
        local invocation=0123456789abcdef0123456789abcdef
        case "$variant" in
          not-loaded) load=not-found active=inactive sub=dead pid=0 invocation='' ;;
          inactive) active=inactive sub=dead pid=0 ;;
          failed | deadline) active=failed sub=failed pid=0 ;;
          no-pid) pid=0 ;;
          unknown) active=unknown ;;
          malformed) pid='10 0' ;;
          duplicate) printf 'MainPID=100\n' ;;
          generation) [[ "$snapshot" == 0 ]] || invocation=1123456789abcdef0123456789abcdef ;;
        esac
        printf 'LoadState=%s\nActiveState=%s\nSubState=%s\nMainPID=%s\nInvocationID=%s\n' \
          "$load" "$active" "$sub" "$pid" "$invocation"
        ;;
      stat)
        if [[ "${!#}" == /proc/100/exe && "$variant" == old-inode ]]; then
          printf '81:451\n'
        else
          printf '81:452\n'
        fi
        ;;
      cat) printf '100 (native ) name) S 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 500 0\n' ;;
      *) return 68 ;;
    esac
  }

  activation_callback() {
    [[ "$1" == 100 && "$2" == 0123456789abcdef0123456789abcdef && "$3" =~ ^[1-5]$ ]] || return 90
    snapshot=1
    case "$variant" in
      callback-unready) return 1 ;;
      callback-error) return 74 ;;
    esac
  }

  quiet() { "$@" > /dev/null; }
  sleep() { SECONDS=$((SECONDS + 121)); }
  action=svc_activation_check
  [[ "$variant" != deadline ]] || action=svc_activation_wait
  callback=activation_callback
  [[ "$variant" != bad-callback ]] || callback='echo unexpected'
  case "$mode" in
    conditional) if "$action" demo.service "$exe" "$callback"; then exit 0; else exit "$?"; fi ;;
    quiet) quiet "$action" demo.service "$exe" "$callback" ;;
    plain) "$action" demo.service "$exe" "$callback" ;;
  esac
  exit
fi

count=0 failures=0
for mode in plain quiet conditional; do
  for row in 'ready 0' 'query-failed 17' 'query-one 69' 'not-loaded 1' \
    'inactive 1' 'failed 1' 'no-pid 1' 'unknown 65' 'malformed 65' \
    'duplicate 65' 'old-inode 1' 'generation 1' 'callback-unready 1' \
    'callback-error 74' 'bad-callback 65' 'deadline 124'; do
    read -r variant expected <<< "$row"
    count=$((count + 1))
    actual=0
    bash "$0" case "$variant" "$mode" > /dev/null 2>&1 || actual=$?
    if [[ "$actual" != "$expected" ]]; then
      printf 'FAIL %s/%s: expected %s, got %s\n' "$mode" "$variant" "$expected" "$actual" >&2
      failures=$((failures + 1))
    fi
  done
done
printf 'SERVICE_ACTIVATION_RESULT cases=%s failures=%s\n' "$count" "$failures"
((failures == 0))
