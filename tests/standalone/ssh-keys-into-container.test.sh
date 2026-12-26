#!/usr/bin/env bash
# The selected SSH keys reach the container, also when pct push reports a copy that
# never happened, and an installation without them is not called a success.
set -euo pipefail

ROOT=$(realpath "$(dirname "${BASH_SOURCE[0]}")/../..")
work=$(mktemp -d)/"with a space"
mkdir "$work"
trap 'rm -rf "${work%/*}"' EXIT
# shellcheck source=/dev/null
source "$ROOT/misc/bundle.func"
# shellcheck source=/dev/null
source <(sed -n '/^install_ssh_keys_into_ct() {/,/^}/p' "$ROOT/misc/build.func")

check() {
  if [[ "$1" == "$2" ]]; then
    printf 'PASS %s\n' "$3"
  else
    printf 'FAIL %s expected <%s>, got <%s>\n' "$3" "$2" "$1" >&2
    exit 1
  fi
}

msg_info() { :; }
msg_ok() { printf 'ok %s\n' "$*" >> "$work/said"; }
msg_warn() { :; }
msg_error() { printf 'error %s\n' "$*" >> "$work/said"; }
# The container is a directory. push fails the way the real one does: with success.
pct() {
  local action=$1
  shift 2
  if [[ "$action" == push ]]; then
    [[ "$PUSH" == lost ]] || cp "$1" "$work/ct$2"
    return 0
  fi
  [[ "$1" != -- ]] || shift
  case "$1" in
    sha256sum) sha256sum -- "$work/ct$3" ;;
    sh)
      [[ "$FULL" != yes || "$3" != cat* ]] || return 1
      sh -c "${3//\/root\/.ssh/"'$work/ct/root/.ssh'"}"
      ;;
    *) return 97 ;;
  esac
}

export CTID=100 SSH=yes SSH_KEYS_FILE="$work/keys"
printf 'ssh-ed25519 AAAA one\nssh-ed25519 BBBB two\n' > "$SSH_KEYS_FILE"
for case in 'works no 0' 'lost no 0' 'lost yes 1'; do
  read -r PUSH FULL expected <<< "$case"
  rm -rf "$work/ct" "$work/said"
  mkdir "$work/ct"
  status=0
  install_ssh_keys_into_ct || status=$?
  check "$status" "$expected" "push $PUSH, disk full $FULL: status"
  if [[ "$expected" == 0 ]]; then
    check "$(cat "$work/ct/root/.ssh/authorized_keys")" "$(cat "$SSH_KEYS_FILE")" "push $PUSH, disk full $FULL: every key arrived"
  else
    check "$(cat "$work/said")" 'error write authorized_keys failed' "push $PUSH, disk full $FULL: reported"
  fi
done
