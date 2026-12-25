#!/usr/bin/env bash
# Cold original LXC consumers; transport is modeled, framework owners are real.
# Sourced by one discovered member per app.
# shellcheck disable=SC2034,SC2154
script_type=lxc
variants=(fresh update fresh-transfer fresh-partial fresh-empty fresh-interpreter
  update-transfer update-partial update-empty update-interpreter)
runtime_hooks_variant() {
  case "$variant" in
    fresh-*) role=install fault=${variant#fresh-} ;;
    update-*) fault=${variant#update-} ;;
  esac
}
runtime_hooks_model() {
  # The actual error handler writes its sentinel inside this private mount.
  mount --bind "$c/root" /root
  export INSTALL_LOG="$BUILD_LOG" SESSION_ID=installer-transport
  : > "$INSTALL_LOG"
  msg_info() { :; }
  msg_ok() { printf 'ok %s\n' "$*"; }
  msg_warn() { :; }
  msg_error() { printf 'error %s\n' "$*"; }
  setup_docker() { :; }
  apt() { :; }
  curl() {
    local expected_url
    case "$APP_CASE" in
      coolify) expected_url=https://cdn.coollabs.io/coolify/install.sh ;;
      dokploy) expected_url=https://dokploy.com/install.sh ;;
      *) return 92 ;;
    esac
    [[ $# == 4 && "$1" == -fsSL && "$2" == -o && "$4" == "$expected_url" ]] || return 91
    printf 'requested\n' >> "$c/requests"
    [[ "$APP_FAULT" != transfer ]] || return 17
    if [[ "$APP_FAULT" == empty ]]; then
      : > "$3"
      return 0
    fi
    command cp -- "$c/installer" "$3" || return $?
    [[ "$APP_FAULT" != partial ]] || return 17
  }
}
runtime_hooks_setup() {
  mkdir -p "$c/app" "$c/etc/dokploy"
  printf 'old installer consumer\n' > "$c/consumer"
  : > "$c/requests"
  cat > "$c/installer" << 'INSTALLER'
#!/bin/bash
set -euo pipefail
# SOURCE_BYTES_MUST_NOT_BE_LOGGED
cmp -- "$0" "$APP_FIXTURE/installer"
printf '%s\n' "$#" > "$APP_FIXTURE/argc"
[[ "$APP_FAULT" != interpreter ]] || exit 43
printf 'native-installer-stdout\n'
printf 'native-installer-stderr\n' >&2
printf 'new installer consumer\n' > "$APP_FIXTURE/consumer"
INSTALLER
}
runtime_hooks_expected() {
  case "$fault" in transfer | partial) expected=17 ;; empty) expected=65 ;; interpreter) expected=43 ;; esac
}
runtime_hooks_installer_output_assert() {
  local destination=$1 other=$2 token
  if [[ "$mode" == no ]]; then destination=$2 other=$1; fi
  for token in native-installer-stdout native-installer-stderr; do
    check "$(grep -Fxc "$token" "$destination" || true)" 1 "$app/$variant/$mode native output at selected destination"
    check "$(grep -Fxc "$token" "$other" || true)" 0 "$app/$variant/$mode native output not duplicated"
  done
}
runtime_hooks_assert() {
  check "$(cat "$c/consumer")" "$([[ "$expected" == 0 ]] && printf 'new installer consumer' || printf 'old installer consumer')" "$app/$variant actual LXC installer consumer"
  case "$fault" in
    transfer | partial | empty) check "$(test -f "$c/argc" && printf ran || printf absent)" absent "$app/$variant failed producer never executes bytes" ;;
    *) check "$(cat "$c/argc")" 0 "$app/$variant LXC preserves no-argument installer invocation" ;;
  esac
  if [[ "$role" == install && "$expected" != 0 ]]; then
    check "$(cat "$c/root/.install-installer-transport.failed")" "$expected" "$app/$variant framework install sentinel retains exact failure"
  elif [[ "$expected" == 0 ]]; then
    check "$(test -e "$c/root/.install-installer-transport.failed" && printf present || printf absent)" absent "$app/$variant no false install failure"
    runtime_hooks_installer_output_assert "$c/output" "$c/build.log"
  fi
  check "$(grep -l 'SOURCE_BYTES_MUST_NOT_BE_LOGGED' "$c/output" "$c/build.log" | wc -l)" 0 "$app/$variant downloaded source is not logged"
}
runtime_hooks_retry_assert() {
  check "$(cat "$c/consumer")" 'new installer consumer' "$app/$variant pending retry reaches actual LXC consumer"
  check "$(grep -c '^requested$' "$c/requests")" 2 "$app/$variant retry repeats checked transfer"
  check "$(cat "$c/argc")" 0 "$app/$variant retry retains installer arguments"
  runtime_hooks_installer_output_assert "$c/retry-output" "$c/retry.log"
}
