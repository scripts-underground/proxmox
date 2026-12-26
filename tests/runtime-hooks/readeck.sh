#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/release-outcomes.sh"
app=readeck
release_components=(readeck)
release_repos=(readeck/readeck)
release_providers=(codeberg)
release_tags=(v2.0.0)
release_assets=("readeck-2.0.0-linux-$(dpkg --print-architecture)")
release_formats=(singlefile)
release_executable=/opt/readeck/readeck
variants+=(extract-one)

runtime_hooks_setup() {
  release_outcomes_setup
  printf 'operator config\n' > "$c/opt/readeck/config.toml"
  printf 'operator database\n' > "$c/opt/readeck/db.sqlite3"
  release_outcomes_write_executable "$c$release_executable" 'installed v1.0.0'
  release_outcomes_write_executable "$c/payloads/readeck/consumer" 'selected v2.0.0'
  release_outcomes_snapshot
}
release_outcomes_state_assert() {
  check "$(cat "$c/opt/readeck/config.toml")" 'operator config' "$app/$mode/$variant retains config"
  check "$(cat "$c/opt/readeck/db.sqlite3")" 'operator database' "$app/$mode/$variant retains database"
}
runtime_hooks_main "$@"
