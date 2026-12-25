#!/usr/bin/env bash
# Real cold checker, prebuild publisher and backup/restore; controlled service.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/release-outcomes.sh"
app=dynacat
release_components=(dynacat)
release_repos=(Panonim/dynacat)
release_providers=(gh)
release_tags=(v2.0.0)
release_assets=(dynacat-linux-amd64.tar.gz)
release_formats=(prebuild)
release_executable=/opt/dynacat/dynacat

runtime_hooks_setup() {
  release_outcomes_setup
  local path
  for path in config/dynacat.yml assets/operator.png data/dynacat.db; do
    mkdir -p "$c/opt/dynacat/${path%/*}" "$c/payloads/dynacat/${path%/*}"
    printf 'operator %s\n' "$path" > "$c/opt/dynacat/$path"
    printf 'incoming default %s\n' "$path" > "$c/payloads/dynacat/$path"
  done
  release_outcomes_write_executable "$c$release_executable" 'installed v1.0.0'
  release_outcomes_write_executable "$c/payloads/dynacat/dynacat" 'selected v2.0.0'
  release_outcomes_snapshot
}
release_outcomes_state_assert() {
  local path
  for path in config/dynacat.yml assets/operator.png data/dynacat.db; do
    check "$(cat "$c/opt/dynacat/$path")" "operator $path" "$app/$mode/$variant retained $path"
  done
}
runtime_hooks_main "$@"
