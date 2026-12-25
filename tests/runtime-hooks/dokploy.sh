#!/usr/bin/env bash
# External installer/Docker models, cold shared-producer lifecycle commands.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/harness.sh"
app=dokploy
script_type=addon
variants=(fresh update release-transport-error
  fresh-transfer fresh-partial fresh-empty fresh-interpreter
  update-partial update-empty update-interpreter)
hook_paths=()
runtime_hooks_variant() {
  case "$variant" in
    release-transport-error) fault=checker ;;
    fresh-*) role=install fault=${variant#fresh-} ;;
    update-*) fault=${variant#update-} ;;
  esac
}
runtime_hooks_model() {
  msg_info() { :; }
  msg_ok() { printf 'ok %s\n' "$*"; }
  msg_error() { printf 'error %s\n' "$*"; }
  msg_warn() { printf 'warn %s\n' "$*"; }
  apt() { :; }
  if [[ "$APP_ROLE" == uninstall ]]; then export PATH="$c/bin:$PATH"; else
    docker() { printf 'Docker version fixture\n'; }
  fi
  curl() {
    [[ $# == 4 && "$1" == -fsSL && "$2" == -o && "$4" == https://fixture.invalid/install.sh ]] || return 91
    printf 'requested\n' >> "$c/requests"
    case "$APP_FAULT" in checker | transfer) return 17 ;; esac
    if [[ "$APP_FAULT" == empty ]]; then
      : > "$3"
      return 0
    fi
    command cp -- "$c/installer" "$3" || return $?
    [[ "$APP_FAULT" != partial ]] || return 17
  }
}
runtime_hooks_setup() {
  mkdir -p "$c/app"
  printf 'var_addon_install_path=%q\nvar_addon_installer_url=https://fixture.invalid/install.sh\n' "$c/app" > "$c/context.sh"
  printf 'yes\n' > "$c/stdin"
  printf 'old installer consumer\n' > "$c/consumer"
  : > "$c/requests"
  touch "$c/build.log" "$c/retry.log"
  cat > "$c/installer" << 'INSTALLER'
#!/bin/bash
set -euo pipefail
# SOURCE_BYTES_MUST_NOT_BE_LOGGED
cmp -- "$0" "$APP_FIXTURE/installer"
printf '%s\n' "$#" > "$APP_FIXTURE/argc"
printf '%s' "$*" > "$APP_FIXTURE/argv"
[[ "$APP_FAULT" != interpreter ]] || exit 43
printf 'native-installer-stdout\n'
printf 'native-installer-stderr\n' >&2
printf 'new installer consumer\n' > "$APP_FIXTURE/consumer"
INSTALLER
}
runtime_hooks_expected() {
  case "$fault" in checker | transfer | partial) expected=17 ;; empty) expected=65 ;; interpreter) expected=43 ;; esac
}
runtime_hooks_assert() {
  check "$(cat "$c/consumer")" "$([[ "$rc" == 0 ]] && printf 'new installer consumer' || printf 'old installer consumer')" "$app/$variant external installer consumer"
  case "$fault" in
    checker | transfer | partial | empty) check "$(test -f "$c/argc" && printf ran || printf absent)" absent "$app/$variant failed producer never reaches interpreter" ;;
    *) runtime_hooks_installer_args_assert ;;
  esac
  if [[ "$role" == install ]]; then
    check "$(test -f "$c/addons/$pending_key" && printf present || printf absent)" "$([[ "$expected" == 0 ]] && printf present || printf absent)" "$app/$variant completion marker follows installer outcome"
  fi
  check "$(grep -l 'SOURCE_BYTES_MUST_NOT_BE_LOGGED' "$c/output" "$c/build.log" 2> /dev/null | wc -l)" 0 "$app/$variant no downloaded source in logs"
  if [[ "$expected" == 0 ]]; then runtime_hooks_installer_output_assert "$c/output" "$c/build.log"; fi
}
runtime_hooks_installer_args_assert() {
  local argc=0 argv=''
  if [[ "$role" == update ]]; then argc=1 argv=update; fi
  check "$(cat "$c/argc")" "$argc" "$app/$variant native installer argument count"
  check "$(cat "$c/argv")" "$argv" "$app/$variant native installer arguments"
}
runtime_hooks_installer_output_assert() {
  local visible=$1 logged=$2 destination=$1 other=$2 token
  if [[ "$mode" == no ]]; then destination=$logged other=$visible; fi
  for token in native-installer-stdout native-installer-stderr; do
    check "$(grep -Fxc "$token" "$destination" || true)" 1 "$app/$variant/$mode native output at selected destination"
    check "$(grep -Fxc "$token" "$other" 2> /dev/null || true)" 0 "$app/$variant/$mode native output not duplicated"
  done
}
runtime_hooks_retry_assert() {
  check "$(grep -c '^requested$' "$c/requests")" 2 "$app pending retry repeats checked transfer"
  check "$(cat "$c/consumer")" 'new installer consumer' "$app ordinary pending retry executes installer"
  runtime_hooks_installer_args_assert
  runtime_hooks_installer_output_assert "$c/retry-output" "$c/retry.log"
}
runtime_hooks_more_cases() {
  for mode in no yes; do
    for fault in none query scale remove network volume empty; do
      c="$work/$mode $fault"
      mkdir -p "$c"/{bin,tmp,app/compose/foreign/files,state/service,state/container,state/network,state/volume,state/secret}
      printf 'saved configuration\n' > "$c/app/data"
      printf 'foreign bind data\n' > "$c/app/compose/foreign/files/canary"
      for resource in 'container foreign-container' 'volume foreign-volume' 'network foreign-network' 'network foreign-unused-network' 'service dokploy-extra-service' 'volume dokploy-extra-volume'; do
        read -r kind name <<< "$resource"
        : > "$c/state/$kind/$name"
      done
      if [[ "$fault" != empty ]]; then
        for kind in service volume; do
          for name in dokploy dokploy-postgres dokploy-redis; do : > "$c/state/$kind/$name"; done
        done
        : > "$c/state/container/dokploy-traefik"
        : > "$c/state/network/dokploy-network"
        for name in dokploy_postgres_password dokploy_auth_secret; do : > "$c/state/secret/$name"; done
      fi
      cat > "$c/bin/docker" << 'MODEL'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$CASE_ROOT/events"
case "$1 $2" in
  'service ls' | 'container ls' | 'volume ls' | 'network ls' | 'secret ls')
    [[ "$FAULT" != query ]] || exit 46
    [[ "$FAULT" != empty ]] || exit 0
    case "$1" in
      service) printf 'dokploy\ndokploy-postgres\ndokploy-redis\ndokploy-extra-service\n' ;;
      container) printf 'dokploy-traefik\nforeign-container\n' ;;
      volume) printf 'dokploy\ndokploy-postgres\ndokploy-redis\nforeign-volume\ndokploy-extra-volume\n' ;;
      network) printf 'dokploy-network\nforeign-network\nforeign-unused-network\n' ;;
      secret) printf 'dokploy_postgres_password\ndokploy_auth_secret\n' ;;
    esac
    ;;
  'service scale') [[ "$FAULT" != scale ]] || exit 47 ;;
  'service rm' | 'container rm' | 'volume rm' | 'network rm' | 'secret rm')
    case "${!#}" in dokploy | dokploy-postgres | dokploy-redis | dokploy-traefik | dokploy-network | dokploy_postgres_password | dokploy_auth_secret) ;; *) exit 91 ;; esac
    [[ "$FAULT" != remove || "$1" != service ]] || exit 48
    [[ "$FAULT" != network || "$1" != network ]] || exit 49
    [[ "$FAULT" != volume || "$1" != volume ]] || exit 50
    rm -f "$CASE_ROOT/state/$1/${!#}"
    ;;
  'ps -aq') printf 'foreign-container\ndokploy-traefik\n' ;;
  'stop foreign-container' | 'rm foreign-container') rm -f "$CASE_ROOT/state/container/foreign-container" ;;
  'network prune') rm -f "$CASE_ROOT/state/network/foreign-unused-network" ;;
  *) exit 92 ;;
esac
MODEL
      chmod +x "$c/bin/docker"
      rc=0
      role=uninstall variant=$fault
      printf 'var_addon_install_path=%q\n' "$c/app" > "$c/context.sh"
      runtime_hooks_prepare
      runtime_hooks_invoke uninstall "$fault" "$c/output" "$c/build.log" "$c/errors.log" || rc=$?
      expected=0
      case "$fault" in query) expected=46 ;; scale) expected=47 ;; remove) expected=48 ;; network) expected=49 ;; volume) expected=50 ;; esac
      check "$rc" "$expected" "dokploy/$mode/$fault status"
      runtime_hooks_uninstall_assert
      check "$(cat "$c/app/compose/foreign/files/canary" 2> /dev/null || true)" 'foreign bind data' "dokploy/$mode/$fault retains inside-root bind data"
      for resource in 'container foreign-container' 'volume foreign-volume' 'network foreign-network' 'network foreign-unused-network' 'service dokploy-extra-service' 'volume dokploy-extra-volume'; do
        read -r kind name <<< "$resource"
        check "$(test -e "$c/state/$kind/$name" && printf kept || printf lost)" kept "dokploy/$fault retains $kind $name"
      done
      if [[ "$expected" == 0 ]]; then
        for resource in 'service dokploy' 'service dokploy-postgres' 'service dokploy-redis' 'container dokploy-traefik' 'network dokploy-network' 'volume dokploy' 'volume dokploy-postgres' 'volume dokploy-redis' 'secret dokploy_postgres_password' 'secret dokploy_auth_secret'; do
          read -r kind name <<< "$resource"
          check "$(test -e "$c/state/$kind/$name" && printf present || printf absent)" absent "dokploy/$fault removes $kind $name"
        done
        if [[ "$fault" == none ]]; then
          for name in dokploy dokploy-postgres dokploy-redis; do
            check "$(grep -Fxc "service scale --detach=false $name=0" "$c/events" || true)" 1 "dokploy converges $name before service removal"
            check "$(grep -Fxc "service rm $name" "$c/events" || true)" 1 "dokploy explicitly removes service $name"
            check "$(grep -Fxc "volume rm $name" "$c/events" || true)" 1 "dokploy explicitly removes volume $name"
          done
        fi
        check "$(cat "$c/app/data" 2> /dev/null || true)" 'saved configuration' "dokploy retains install directory after Docker success"
        check "$(grep -Fxc "warn Retained directory $c/app; it may contain deployment data." "$c/output" || true)" 1 "dokploy notice names the exact retained directory and deployment data"
        printf -v remove_command 'rm -rf -- %q' "$c/app"
        check "$(grep -Fxc "warn To remove it manually: $remove_command" "$c/output" || true)" 1 "dokploy notice provides a shell-quoted removal command"
      else
        check "$(cat "$c/app/data" 2> /dev/null || true)" 'saved configuration' "dokploy/$fault retains configuration on failure"
        check "$(grep -c 'has been uninstalled' "$c/output" || true)" 0 "dokploy/$fault no false success"
      fi
    done
  done
}
runtime_hooks_main "$@"
