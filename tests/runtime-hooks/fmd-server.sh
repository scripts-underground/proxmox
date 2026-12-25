#!/usr/bin/env bash
# Real GitLab request/selector, native ZIP and real backup/restore consumers.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/release-outcomes.sh"
app=fmd-server
release_components=(fmd-server)
release_repos=(fmd-foss/fmd-server)
release_providers=(gl)
release_tags=(v2.0.0)
release_assets=(fmd-server-v2.0.0.zip)
release_formats=(zip)
release_executable="/opt/fmd-server/fmd-server-$(dpkg --print-architecture)"

runtime_hooks_setup() {
  release_outcomes_setup
  mkdir -p "$c/opt/fmd-server/db" "$c/payloads/fmd-server/db"
  printf 'operator config\n' > "$c/opt/fmd-server/config.yml"
  printf 'operator database\n' > "$c/opt/fmd-server/db/data"
  printf 'incoming config\n' > "$c/payloads/fmd-server/config.yml"
  printf 'incoming database\n' > "$c/payloads/fmd-server/db/data"
  release_outcomes_write_executable "$c$release_executable" 'installed v1.0.0'
  release_outcomes_write_executable "$c/payloads/fmd-server/${release_executable##*/}" 'selected v2.0.0'
  release_outcomes_snapshot
}
release_outcomes_state_assert() {
  check "$(cat "$c/opt/fmd-server/config.yml")" 'operator config' "$app/$mode/$variant retains config"
  check "$(cat "$c/opt/fmd-server/db/data")" 'operator database' "$app/$mode/$variant retains database"
}
runtime_hooks_main "$@"
