#!/usr/bin/env bash
# APT, configuration validation and systemd are external-effect models. The
# cold bundles, password generator, configuration and preservation are real.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/harness.sh"

app=haproxy
script_type=lxc
variants=(fresh trace entropy-failure missing-config missing-app invalid-preflight index-failure upgrade-failure invalid-after-upgrade restart-failure ordinary forced)
hook_paths=(/var/lib/haproxy haproxy-state)

runtime_hooks_variant() {
  case "$variant" in
    trace) role=install fault=trace ;;
    entropy-failure) role=install fault=entropy ;;
    invalid-preflight | index-failure | upgrade-failure | invalid-after-upgrade | restart-failure) fault=$variant ;;
  esac
}

runtime_hooks_expected() {
  case "$variant" in
    entropy-failure) expected=51 ;;
    missing-config | missing-app) expected=1 ;;
    invalid-preflight) expected=52 ;;
    index-failure) expected=53 ;;
    upgrade-failure) expected=54 ;;
    invalid-after-upgrade) expected=55 ;;
    restart-failure) expected=56 ;;
  esac
}

runtime_hooks_model() {
  openssl() {
    printf 'entropy\n' >> "$c/order"
    if [[ "$APP_FAULT" == entropy ]]; then
      printf 'PartialEntropyThatMustNotBePublished\n'
      return 51
    fi
    command openssl "$@"
  }
  dpkg-query() {
    [[ "$*" == '-W -f=${Status} haproxy' ]] || return 64
    printf 'package-check\n' >> "$c/order"
    [[ -f "$c/package-installed" ]] || return 1
    printf 'install ok installed\n'
  }
  apt() {
    case "$*" in
      'install -y haproxy openssl')
        printf 'install\n' >> "$c/order"
        ;;
      '-o APT::Update::Error-Mode=any update')
        printf 'index force=%s\n' "${UPDATE_FORCE:-0}" >> "$c/order"
        [[ "$APP_FAULT" != index-failure ]] || return 53
        ;;
      '-o Dpkg::Options::=--force-confold install -y --only-upgrade haproxy')
        printf 'upgrade\n' >> "$c/order"
        [[ "${DEBIAN_FRONTEND:-}" == noninteractive ]] || return 64
        [[ "$APP_FAULT" != upgrade-failure ]] || return 54
        : > "$c/upgrade-complete"
        ;;
      *) return 64 ;;
    esac
    printf 'APT fixture ran\n'
  }
  haproxy() {
    [[ "$*" == "-c -f $c/etc/haproxy/haproxy.cfg" && -s "$3" ]] || return 64
    printf 'validate\n' >> "$c/order"
    [[ "$APP_FAULT" != invalid-preflight ]] || return 52
    [[ "$APP_FAULT" != invalid-after-upgrade || ! -e "$c/upgrade-complete" ]] || return 55
  }
  systemctl() {
    case "$*" in
      'enable -q haproxy') printf 'enable\n' >> "$c/order" ;;
      'restart haproxy')
        printf 'restart\n' >> "$c/order"
        [[ "$APP_FAULT" != restart-failure ]] || return 56
        ;;
      *) return 64 ;;
    esac
    printf '%s\n' "$*" >> "$c/services"
  }
  if [[ "$APP_FAULT" == trace ]]; then set -x; fi
}

haproxy_saved_state() {
  local path
  for path in "$c/etc/haproxy/haproxy.cfg" "$c/etc/systemd/system/haproxy.service" \
    "$c/etc/systemd/system/haproxy.service.d/operator.conf" "$c/haproxy-state/operator-data"; do
    if [[ -e "$path" ]]; then
      stat -c '%u:%g:%a:%i %n' "$path"
      sha256sum "$path"
    fi
  done
}

runtime_hooks_setup() {
  : > "$c/order"
  mkdir -p "$c/etc/haproxy"
  if [[ "$role" == install ]]; then
    # Debian ships an existing conffile; a restrictive umask alone is insufficient.
    printf 'vendor config\n' > "$c/etc/haproxy/haproxy.cfg"
    chmod 0644 "$c/etc/haproxy/haproxy.cfg"
  else
    mkdir -p "$c/etc/systemd/system/haproxy.service.d" "$c/haproxy-state"
    printf 'listen operator\n  stats auth admin:FixtureOperatorCredential\n' > "$c/etc/haproxy/haproxy.cfg"
    printf '[Service]\nRestart=on-failure\n' > "$c/etc/systemd/system/haproxy.service"
    printf '[Service]\nRestartSec=2s\n' > "$c/etc/systemd/system/haproxy.service.d/operator.conf"
    printf 'operator data\n' > "$c/haproxy-state/operator-data"
    chmod 0600 "$c/etc/haproxy/haproxy.cfg" "$c/etc/systemd/system/haproxy.service.d/operator.conf" "$c/haproxy-state/operator-data"
    [[ "$variant" == missing-app ]] || : > "$c/package-installed"
    case "$variant" in
      missing-config) mv "$c/etc/haproxy/haproxy.cfg" "$c/missing-config" ;;
      forced) printf 'interrupted update\n' > "$c/state/haproxy" ;;
    esac
  fi
  haproxy_saved_state > "$c/saved-state"
}

haproxy_assert_private() {
  local credential=$1
  check "$(grep -lF -- "$credential" "$c"/{output,build.log,errors.log,retry-output,retry.log,retry-errors.log} 2> /dev/null || true)" '' \
    "HAProxy $variant does not report the credential"
}

haproxy_assert_install() {
  local config=$c/etc/haproxy/haproxy.cfg credential
  if [[ "$variant" == entropy-failure ]]; then
    check "$(haproxy_saved_state)" "$(cat "$c/saved-state")" 'HAProxy entropy failure preserves the vendor config'
    check "$(cat "$c/order")" $'install\nentropy' 'HAProxy entropy failure stops before validation or service actions'
    haproxy_assert_private PartialEntropyThatMustNotBePublished
    return
  fi

  check "$(stat -c '%u:%g:%a' "$config")" 0:0:600 'HAProxy makes the existing config root-only'
  check "$(grep -E '^  stats auth admin:[a-zA-Z0-9]{24}$' "$config" | wc -l)" 1 'HAProxy writes one checked 24-character password'
  credential=$(sed -n 's/^  stats auth admin://p' "$config")
  haproxy_assert_private "$credential"
  if [[ "$variant" == trace ]]; then
    check "$(grep -Ec '^\++ (local config=|set \+x)' "$c/output" || true)" 2 'HAProxy confines tracing suppression to the credential subshell'
  fi
  check "$(grep -E '^listen stats$|^  (bind|stats (enable|uri|refresh))' "$config")" \
    $'listen stats\n  bind *:80\n  stats enable\n  stats uri /\n  stats refresh 10s' 'HAProxy serves the default stats listener on HTTP 80'
  check "$(grep -Ec '^[[:space:]]*(stats (admin|socket)|frontend |backend )' "$config" || true)" 0 \
    'HAProxy leaves statistics read-only and backends unconfigured'
  check "$(cat "$c/order")" $'install\nentropy\nvalidate\nenable\nrestart' 'HAProxy validates config before enabling and restarting'
}

runtime_hooks_assert() {
  if [[ "$variant" == fresh && "$mode" == yes ]]; then
    check "$(grep -c 'APT fixture ran' "$c/output" || true)" 1 'HAProxy verbose STD shows package output'
  elif [[ "$variant" == fresh ]]; then
    check "$(grep -c 'APT fixture ran' "$c/output" || true)" 0 'HAProxy quiet STD hides package output from the terminal'
    check "$(grep -c 'APT fixture ran' "$c/build.log" || true)" 1 'HAProxy quiet STD retains package output in the build log'
  fi
  if [[ "$role" == install ]]; then
    haproxy_assert_install
    return
  fi

  local sequence
  case "$variant" in
    missing-config) sequence='' ;;
    missing-app) sequence='package-check' ;;
    invalid-preflight) sequence=$'package-check\nvalidate' ;;
    index-failure) sequence=$'package-check\nvalidate\nindex force=0' ;;
    upgrade-failure) sequence=$'package-check\nvalidate\nindex force=0\nupgrade' ;;
    invalid-after-upgrade) sequence=$'package-check\nvalidate\nindex force=0\nupgrade\nvalidate' ;;
    forced) sequence=$'package-check\nvalidate\nindex force=1\nupgrade\nvalidate\nrestart' ;;
    ordinary | restart-failure) sequence=$'package-check\nvalidate\nindex force=0\nupgrade\nvalidate\nrestart' ;;
  esac
  check "$(cat "$c/order")" "$sequence" "HAProxy $variant stops or advances at the exact effect boundary"
  check "$(haproxy_saved_state)" "$(cat "$c/saved-state")" "HAProxy $variant preserves operator bytes, mode, ownership and inode"
  check "$(cat "$c/home/.haproxy")" old "HAProxy $variant does not manage a release marker"
  if [[ "$expected" != 0 ]]; then
    check "$(grep -c 'Updated HAProxy' "$c/output" || true)" 0 "HAProxy $variant does not claim success"
  fi
  haproxy_assert_private FixtureOperatorCredential
  sha256sum "$c/local/sbin/update" > "$c/update.sha256"
}

runtime_hooks_retry_needed() { [[ "$variant" == index-failure ]]; }
runtime_hooks_retry_assert() {
  check "$(cat "$c/order")" \
    $'package-check\nvalidate\nindex force=0\npackage-check\nvalidate\nindex force=1\nupgrade\nvalidate\nrestart' \
    'HAProxy ordinary retry sees pending state and runs the same checked upgrade'
  check "$(cat "$c/services")" 'restart haproxy' 'HAProxy restarts only after successful retry'
  check "$(haproxy_saved_state)" "$(cat "$c/saved-state")" 'HAProxy retry preserves operator state'
  check "$(sha256sum -c --status "$c/update.sha256" && printf unchanged)" unchanged 'HAProxy retry uses the same frozen updater'
  haproxy_assert_private FixtureOperatorCredential
}

runtime_hooks_main "$@"
