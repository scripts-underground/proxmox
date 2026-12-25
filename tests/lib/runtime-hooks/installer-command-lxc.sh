#!/usr/bin/env bash
# Original full hooks: native installer arguments, install sentinel and frozen retry.
# Members supply installer_url/installer_args/role and their filesystem setup.
# shellcheck disable=SC2034,SC2154
script_type=lxc
variants=(none transfer partial empty interpreter)
runtime_hooks_variant() {
  role=$installer_role fault=$variant
}
runtime_hooks_model() {
  mount --bind "$c/root" /root
  export SESSION_ID=installer-command
  : > "$BUILD_LOG"
  # Only container creation sets INSTALL_LOG; an update run never has it.
  if [[ "$APP_ROLE" == install ]]; then export INSTALL_LOG="$BUILD_LOG"; fi
  msg_info() { :; }
  msg_ok() { printf 'ok %s\n' "$*"; }
  msg_warn() { :; }
  msg_error() { printf 'error %s\n' "$*"; }
  apt-get() { :; }
  curl() {
    [[ $# == 4 && "$1" == -fsSL && "$2" == -o && "$4" == "$installer_url" ]] || return 91
    printf '%s\n' "$4" >> "$c/requests"
    printf '%s\n' "$3" >> "$c/downloads"
    [[ "$APP_FAULT" != transfer ]] || return 17
    if [[ "$APP_FAULT" == empty ]]; then
      : > "$3"
      return 0
    fi
    command cp -- "$c/installer" "$3" || return $?
    [[ "$APP_FAULT" != partial ]] || return 17
    printf complete > "$c/transfer-complete"
  }
}
runtime_hooks_setup() {
  mkdir -p "$c/app"
  : > "$c/requests"
  : > "$c/downloads"
  printf 'old consumer\n' > "$c/consumer"
  printf '%s\0' "${installer_args[@]}" > "$c/expected-args"
  cat > "$c/installer" << 'INSTALLER'
#!/bin/bash
set -euo pipefail
# SOURCE_BYTES_MUST_NOT_BE_LOGGED
[[ -f "$APP_FIXTURE/transfer-complete" ]]
cmp -- "$0" "$APP_FIXTURE/installer"
printf '%s\0' "$@" > "$APP_FIXTURE/actual-args"
cmp -- "$APP_FIXTURE/actual-args" "$APP_FIXTURE/expected-args"
[[ "$APP_FAULT" != interpreter ]] || exit 43
printf 'new consumer\n' > "$APP_FIXTURE/consumer"
printf 'native-installer-stdout\n'
printf 'native-installer-stderr\n' >&2
INSTALLER
  runtime_hooks_installer_setup
}
runtime_hooks_expected() {
  case "$fault" in transfer | partial) expected=17 ;; empty) expected=65 ;; interpreter) expected=43 ;; esac
}
runtime_hooks_assert() {
  check "$(cat "$c/consumer")" "$([[ "$expected" == 0 ]] && printf 'new consumer' || printf 'old consumer')" "$app/$variant concrete installer consumer"
  check "$(cat "$c/requests")" "$installer_url" "$app/$variant exact installer URL"
  case "$fault" in
    transfer | partial | empty) check "$(test -e "$c/actual-args" && printf ran || printf absent)" absent "$app/$variant no failed-source execution" ;;
    *) check "$(cmp -s "$c/expected-args" "$c/actual-args" && printf exact)" exact "$app/$variant exact script argv" ;;
  esac
  if [[ "$role" == install && "$expected" != 0 ]]; then
    check "$(cat "$c/root/.install-installer-command.failed")" "$expected" "$app/$variant actual install failure sentinel"
  else
    check "$(test -e "$c/root/.install-installer-command.failed" && printf present || printf absent)" absent "$app/$variant no false sentinel"
  fi
  local download
  while IFS= read -r download; do
    check "$(test -e "${download%/*}" && printf present || printf absent)" absent "$app/$variant owned download cleanup"
  done < "$c/downloads"
  check "$(grep -l SOURCE_BYTES_MUST_NOT_BE_LOGGED "$c/output" "$c/build.log" | wc -l)" 0 "$app/$variant source not logged"
  sha256sum "$c/local/sbin/update" > "$c/frozen-before"
  runtime_hooks_installer_assert
}
runtime_hooks_retry_assert() {
  check "$(cat "$c/consumer")" 'new consumer' "$app/$variant frozen retry reaches consumer"
  check "$(wc -l < "$c/requests")" 2 "$app/$variant retry downloads again"
  check "$(cmp -s "$c/expected-args" "$c/actual-args" && printf exact)" exact "$app/$variant retry script argv"
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/frozen-before")" "$app/$variant same frozen updater"
}
