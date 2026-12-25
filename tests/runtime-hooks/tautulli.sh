#!/usr/bin/env bash
# Tautulli's version reader retains raw tags rather than numeric-v normalization.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/release-outcomes.sh"
app=tautulli
release_components=(tautulli)
release_repos=(Tautulli/Tautulli)
release_providers=(gh)
release_tags=(v2.0.0)
release_assets=(source.tar.gz)
release_formats=(tarball)

runtime_hooks_model() {
  release_outcomes_model
  setup_uv() { printf 'python %s\n' "$PYTHON_VERSION" >> "$c/preparation"; }
  uv() {
    printf 'uv %s|%s|%s\n' "$*" "$(cat source-tag)" "$(cat version.txt)" >> "$c/builds"
    case "$*" in
      'venv -c')
        mkdir -p .venv/bin
        printf ':\n' > .venv/bin/activate
        ;;
      'pip install -r requirements.txt' | 'pip install pyopenssl' | 'pip install setuptools<81') ;;
      *) return 65 ;;
    esac
  }
  systemctl() {
    printf '%s\n' "$*" >> "$c/services"
    case "$*" in
      'stop tautulli') ;;
      'start tautulli') cat /opt/Tautulli/{source-tag,version.txt,branch.txt,config.ini,tautulli.db} > "$c/started-consumer" ;;
      *) return 65 ;;
    esac
  }
}
runtime_hooks_setup() {
  release_outcomes_setup
  for log in builds preparation; do : > "$c/$log"; done
  mkdir -p "$c/opt/Tautulli"
  printf 'installed source\n' > "$c/opt/Tautulli/source-tag"
  printf 'v1.0.0\n' > "$c/opt/Tautulli/version.txt"
  printf 'master\n' > "$c/opt/Tautulli/branch.txt"
  printf 'operator config\n' > "$c/opt/Tautulli/config.ini"
  printf 'operator database\n' > "$c/opt/Tautulli/tautulli.db"
  printf 'tautulli v2.0.0\n' > "$c/payloads/tautulli/source-tag"
  printf 'archive placeholder\n' > "$c/payloads/tautulli/version.txt"
  printf 'archive config\n' > "$c/payloads/tautulli/config.ini"
  printf 'archive database\n' > "$c/payloads/tautulli/tautulli.db"
  command cp "$c/home/.tautulli" "$c/marker-before"
}
tautulli_state_assert() {
  check "$(cat "$c/opt/Tautulli/config.ini")" 'operator config' "$app/$mode/$variant config retained"
  check "$(cat "$c/opt/Tautulli/tautulli.db")" 'operator database' "$app/$mode/$variant database retained"
}
tautulli_selected_assert() {
  tautulli_state_assert
  check "$(cat "$c/started-consumer")" "$(printf 'tautulli v2.0.0\nv2.0.0\nmaster\noperator config\noperator database')" "$app/$mode/$variant service consumes selected source and raw display version"
  check "$(cat "$c/opt/Tautulli/version.txt")" v2.0.0 "$app/$mode/$variant raw tag spelling retained"
  check "$(cat "$c/home/.tautulli")" 2.0.0 "$app/$mode/$variant normalized marker remains separate"
  check "$(cat "$c/downloads")" 'https://github.com/Tautulli/Tautulli/archive/refs/tags/v2.0.0.tar.gz' "$app/$mode/$variant exact raw selected archive"
  check "$(cat "$c/attempt-latest")" tautulli "$app/$mode/$variant no moving latest version lookup"
  check "$(grep -cF '|tautulli v2.0.0|v2.0.0' "$c/builds" || true)" 4 "$app/$mode/$variant all dependency consumers see selected source and raw version"
  check "$(cat "$c/services")" "$(printf 'stop tautulli\nstart tautulli')" "$app/$mode/$variant service sequence"
}
runtime_hooks_assert() {
  tautulli_state_assert
  if [[ "$expected" == 0 && "$variant" != no-update ]]; then
    tautulli_selected_assert
  else
    check "$(cat "$c/opt/Tautulli/source-tag")" 'installed source' "$app/$mode/$variant source unchanged"
    check "$(cat "$c/opt/Tautulli/version.txt")" v1.0.0 "$app/$mode/$variant display version unchanged"
    check "$(cmp -s "$c/marker-before" "$c/home/.tautulli" && printf same || printf changed)" same "$app/$mode/$variant marker unchanged"
    local log
    for log in downloads services builds preparation; do check "$(stat -c %s "$c/$log")" 0 "$app/$mode/$variant no $log effects"; done
  fi
  sha256sum "$c/local/sbin/update" > "$c/updater-before-retry"
}
runtime_hooks_retry_assert() {
  tautulli_selected_assert
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/updater-before-retry")" "$app/$mode/$variant identical frozen retry command"
  check "$(grep -c 'redoing it' "$c/retry-output" || true)" 1 "$app/$mode/$variant fresh retry consumes pending"
}
runtime_hooks_main "$@"
