#!/usr/bin/env bash
# Real tag enumeration/check/deployment, with a compiler consuming selected source.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/release-outcomes.sh"
app=drawdb
release_components=(drawdb)
release_repos=(drawdb-io/drawdb)
release_providers=(gh-tag)
release_tags=(v2.0.0)
release_assets=(source.tar.gz)
release_formats=(tarball)

drawdb_observe_selection() {
  printf 'selected=%s\n' "${CHECK_UPDATE_RELEASE-unset}" > "$c/terminal-selection"
}
runtime_hooks_model() {
  release_outcomes_model
  CHECK_UPDATE_RELEASE=stale
  cleanup_lxc() { drawdb_observe_selection; }
  ensure_log_on_host() { drawdb_observe_selection; }
  npm() {
    printf 'npm %s|%s\n' "$*" "$(cat /opt/drawdb/source-tag)" >> "$c/builds"
    if [[ "$*" == 'run build' ]]; then
      mkdir -p dist
      printf '<head>\n</head>\n%s\n' "$(cat /opt/drawdb/source-tag)" > dist/index.html
    fi
    return 0
  }
  systemctl() {
    printf '%s\n' "$*" >> "$c/services"
    printf 'service %s\n' "$*" >> "$c/events"
    case "$*" in
      'stop nginx') ;;
      'start nginx') cat /opt/drawdb/dist/index.html > "$c/started-consumer" ;;
      *) return 65 ;;
    esac
  }
}
runtime_hooks_setup() {
  release_outcomes_setup
  : > "$c/builds"
  mkdir -p "$c/opt/drawdb/dist" "$c/etc/nginx/sites-available"
  printf 'installed drawdb\n' > "$c/opt/drawdb/source-tag"
  printf 'installed frontend\n' > "$c/opt/drawdb/dist/index.html"
  printf 'drawdb v2.0.0\n' > "$c/payloads/drawdb/source-tag"
  printf 'operator nginx config\n' > "$c/etc/nginx/sites-available/drawdb"
  command cp "$c/home/.drawdb" "$c/marker-before"
}
drawdb_selected_assert() {
  check "$(cat "$c/opt/drawdb/source-tag")" 'drawdb v2.0.0' "$app/$mode/$variant checked tag supplies source"
  check "$(grep -cxF 'drawdb v2.0.0' "$c/started-consumer" || true)" 1 "$app/$mode/$variant nginx consumes built selected source"
  check "$(grep -c 'crypto.randomUUID' "$c/started-consumer" || true)" 1 "$app/$mode/$variant real frontend post-processing retained"
  check "$(cat "$c/builds")" "$(printf 'npm ci|drawdb v2.0.0\nnpm run build|drawdb v2.0.0')" "$app/$mode/$variant compiler consumes selected bytes"
  check "$(cat "$c/home/.drawdb")" v2.0.0 "$app/$mode/$variant tag marker retains raw spelling"
  check "$(cat "$c/downloads")" 'https://github.com/drawdb-io/drawdb/archive/refs/tags/v2.0.0.tar.gz' "$app/$mode/$variant exact selected tag download"
  check "$(cat "$c/attempt-latest")" drawdb "$app/$mode/$variant no second moving-latest enumeration"
  check "$(cat "$c/services")" "$(printf 'stop nginx\nstart nginx')" "$app/$mode/$variant stop/build/start order"
  check "$(cat "$c/terminal-selection")" selected=v2.0.0 "$app/$mode/$variant terminal raw selection"
}
runtime_hooks_assert() {
  check "$(cat "$c/etc/nginx/sites-available/drawdb")" 'operator nginx config' "$app/$mode/$variant existing server config retained"
  if [[ "$expected" == 0 && "$variant" != no-update ]]; then
    drawdb_selected_assert
  else
    check "$(cat "$c/terminal-selection")" selected= "$app/$mode/$variant stale tag selection cleared on no-op/error"
    check "$(cat "$c/opt/drawdb/source-tag")" 'installed drawdb' "$app/$mode/$variant source unchanged"
    check "$(cat "$c/opt/drawdb/dist/index.html")" 'installed frontend' "$app/$mode/$variant frontend unchanged"
    check "$(cmp -s "$c/marker-before" "$c/home/.drawdb" && printf same || printf changed)" same "$app/$mode/$variant raw marker unchanged"
    local log
    for log in downloads services builds; do check "$(stat -c %s "$c/$log")" 0 "$app/$mode/$variant no $log effects"; done
    if [[ "$expected" != 0 ]]; then
      check "$(cat "$c/state/$pending_key")" normal "$app/$mode/$variant error retains pending"
      check "$(grep -cE 'No update available|Updated successfully!' "$c/output" || true)" 0 "$app/$mode/$variant error is not a successful no-op"
    fi
  fi
  sha256sum "$c/local/sbin/update" > "$c/updater-before-retry"
}
runtime_hooks_retry_assert() {
  drawdb_selected_assert
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/updater-before-retry")" "$app/$mode/$variant retry uses identical frozen command"
  check "$(grep -c 'redoing it' "$c/retry-output" || true)" 1 "$app/$mode/$variant fresh retry consumes retained pending"
}
runtime_hooks_main "$@"
