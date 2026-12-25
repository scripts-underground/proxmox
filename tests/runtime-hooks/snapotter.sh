#!/usr/bin/env bash
# The migration-only branch is productive on checker1, but never on an error.
# Uses the existing cold producer/invoker with app-specific database assertions:
# this hook explicitly calls PostgreSQL setup even on an installed update.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/release-outcomes.sh"
app=snapotter
release_components=(snapotter)
release_repos=(snapotter-hq/SnapOtter)
release_providers=(gh)
release_tags=(v2.0.0)
release_assets=(snapotter-2.0.0-linux-amd64.tar.gz)
release_formats=(prebuild)
hook_paths=(/app app)
variants=()

runtime_hooks_model() {
  release_outcomes_model
  setup_postgresql() { printf 'postgresql %s\n' "$PG_VERSION" >> "$c/effects"; }
  sudo() {
    [[ "$*" == '-u postgres psql -tAc '* ]] || return 65
    printf 'existing database lookup\n' >> "$c/effects"
    printf '1\n'
  }
  apt() { printf 'apt %s\n' "$*" >> "$c/effects"; }
  uv() { printf 'uv %s\n' "$*" >> "$c/effects"; }
  systemctl() {
    printf '%s\n' "$*" >> "$c/services"
    if [[ "$*" == 'start snapotter' ]]; then cat /opt/snapotter/source-tag > "$c/started-consumer"; fi
    return 0
  }
}
runtime_hooks_setup() {
  release_outcomes_setup
  mkdir -p "$c/opt/snapotter_data" "$c/etc/redis" "$c/etc/systemd/system"
  printf 'installed snapotter\n' > "$c/opt/snapotter/source-tag"
  printf 'snapotter v2.0.0\n' > "$c/payloads/snapotter/source-tag"
  printf 'DATABASE_URL=postgres://snapotter:fixture-password@127.0.0.1:5432/snapotter\nOPERATOR=retained\n' > "$c/opt/snapotter_data/.env"
  case "$variant" in migration-*) printf 'DB_PATH=/opt/snapotter_data/snapotter.db\n' >> "$c/opt/snapotter_data/.env" ;; esac
  printf 'operator SQLite bytes\n' > "$c/opt/snapotter_data/snapotter.db"
  printf '[Unit]\nAfter=network.target\n[Service]\nWorkingDirectory=/opt/snapotter\n' > "$c/etc/systemd/system/snapotter.service"
  printf 'appendonly no\n' > "$c/etc/redis/redis.conf"
  case "$variant" in no-update | migration-current) printf '2.0.0\n' > "$c/home/.snapotter" ;; esac
  for log in services effects; do : > "$c/$log"; done
  command cp "$c/home/.snapotter" "$c/marker-before"
  command cp "$c/opt/snapotter_data/.env" "$c/config-before"
  command cp "$c/etc/systemd/system/snapotter.service" "$c/unit-before"
}
snapotter_assert() {
  local productive=$1 deployed=$2
  check "$(cat "$c/opt/snapotter_data/snapotter.db")" 'operator SQLite bytes' "$app/$mode/$variant retains SQLite bytes"
  check "$(grep '^OPERATOR=' "$c/opt/snapotter_data/.env")" OPERATOR=retained "$app/$mode/$variant retains independent setting"
  if [[ "$productive" == yes ]]; then
    check "$(grep -c '^postgresql 17$' "$c/effects" || true)" 1 "$app/$mode/$variant existing PostgreSQL setup branch reached"
    check "$(grep -c '^existing database lookup$' "$c/effects" || true)" 1 "$app/$mode/$variant existing database branch retained"
    check "$(grep -c '^DB_PATH=' "$c/opt/snapotter_data/.env" || true)" 0 "$app/$mode/$variant migration removes old key"
    check "$(grep '^DATABASE_URL=' "$c/opt/snapotter_data/.env")" 'DATABASE_URL=postgres://snapotter:fixture-password@127.0.0.1:5432/snapotter' "$app/$mode/$variant existing credentials retained"
    check "$(tail -n 1 "$c/services")" 'start snapotter' "$app/$mode/$variant reaches service consumer"
  else
    check "$(stat -c %s "$c/services")" 0 "$app/$mode/$variant no service effects"
    check "$(stat -c %s "$c/effects")" 0 "$app/$mode/$variant no database/package/compiler effects"
    check "$(cmp -s "$c/config-before" "$c/opt/snapotter_data/.env" && printf same || printf changed)" same "$app/$mode/$variant config unchanged"
    check "$(cmp -s "$c/unit-before" "$c/etc/systemd/system/snapotter.service" && printf same || printf changed)" same "$app/$mode/$variant unit unchanged"
  fi
  if [[ "$deployed" == yes ]]; then
    check "$(cat "$c/opt/snapotter/source-tag")" 'snapotter v2.0.0' "$app/$mode/$variant exact selected source"
    check "$(cat "$c/started-consumer")" 'snapotter v2.0.0' "$app/$mode/$variant service consumes selected source"
    check "$(cat "$c/home/.snapotter")" 2.0.0 "$app/$mode/$variant selected marker"
    check "$(cat "$c/downloads")" 'https://fixture.invalid/snapotter/v2.0.0/snapotter-2.0.0-linux-amd64.tar.gz' "$app/$mode/$variant selected raw download"
  else
    check "$(stat -c %s "$c/downloads")" 0 "$app/$mode/$variant no release deployment"
    check "$(cat "$c/opt/snapotter/source-tag")" 'installed snapotter' "$app/$mode/$variant runtime unchanged"
    check "$(cmp -s "$c/marker-before" "$c/home/.snapotter" && printf same || printf changed)" same "$app/$mode/$variant marker unchanged"
    if [[ "$productive" == yes ]]; then check "$(cat "$c/started-consumer")" 'installed snapotter' "$app/$mode/$variant migration-only restarts installed source"; fi
  fi
}
snapotter_case() {
  c="$work/$app-$mode-$variant" role=update fault=none expected=0
  local productive=no deployed=no status=0 retry=0
  case "$variant" in
    selected) productive=yes deployed=yes ;;
    migration-current) productive=yes ;;
    error17 | migration-error17) fault=checker17 expected=17 ;;
    error22 | migration-error22) fault=checker22 expected=22 ;;
  esac
  mkdir -p "$c/"{home,state,local/bin,etc/systemd/system}
  runtime_hooks_setup
  runtime_hooks_prepare
  runtime_hooks_invoke update "$fault" "$c/output" "$c/build.log" "$c/errors.log" || status=$?
  check "$status" "$expected" "$app/$mode/$variant cold terminal status"
  check "$(test -e "$c/state/$app" && printf present || printf absent)" "$([[ "$expected" == 0 ]] && printf absent || printf present)" "$app/$mode/$variant real pending reflects terminal outcome"
  snapotter_assert "$productive" "$deployed"
  if [[ "$expected" != 0 ]]; then
    check "$(cat "$c/state/$app")" normal "$app/$mode/$variant failed lookup retains pending"
    sha256sum "$c/local/sbin/update" > "$c/updater-before-retry"
    runtime_hooks_invoke update none "$c/retry-output" "$c/retry.log" "$c/retry-errors.log" || retry=$?
    check "$retry" 0 "$app/$mode/$variant fresh process retry status"
    check "$(test -e "$c/state/$app" && printf present || printf absent)" absent "$app/$mode/$variant retry clears pending"
    snapotter_assert yes yes
    check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/updater-before-retry")" "$app/$mode/$variant retry frozen updater unchanged"
    check "$(grep -c 'redoing it' "$c/retry-output" || true)" 1 "$app/$mode/$variant retry admits retained pending"
  fi
}
runtime_hooks_more_cases() {
  for mode in no yes; do
    for variant in selected no-update migration-current error17 error22 migration-error17 migration-error22; do snapotter_case; done
  done
}
runtime_hooks_main "$@"
