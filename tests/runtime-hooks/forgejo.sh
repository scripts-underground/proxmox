#!/usr/bin/env bash
# Cold Codeberg outcomes supplement the original direct Forgejo/Readeck cases.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/release-outcomes.sh"
app=forgejo
release_components=(forgejo)
release_repos=(forgejo/forgejo)
release_providers=(codeberg)
release_tags=(v2.0.0)
release_assets=("forgejo-2.0.0-linux-$(dpkg --print-architecture)")
release_formats=(singlefile)
release_executable=/opt/forgejo/forgejo
variants+=(extract-one)

runtime_hooks_setup() {
  release_outcomes_setup
  mkdir -p "$c/etc/forgejo" "$c/opt/forgejo/operator-repositories"
  printf 'operator config\n' > "$c/etc/forgejo/app.ini"
  printf 'operator repository\n' > "$c/opt/forgejo/operator-repositories/data"
  printf '[Service]\nEnvironment=FORGEJO_WORK_DIR=/custom/forgejo\n' > "$c/etc/systemd/system/forgejo.service"
  command cp "$c/etc/systemd/system/forgejo.service" "$c/unit-before"
  release_outcomes_write_executable "$c$release_executable" 'installed v1.0.0'
  release_outcomes_write_executable "$c/payloads/forgejo/consumer" 'selected v2.0.0'
  release_outcomes_snapshot
}
release_outcomes_state_assert() {
  check "$(cat "$c/etc/forgejo/app.ini")" 'operator config' "$app/$mode/$variant retains config"
  check "$(cat "$c/opt/forgejo/operator-repositories/data")" 'operator repository' "$app/$mode/$variant retains repository"
  check "$(cmp -s "$c/unit-before" "$c/etc/systemd/system/forgejo.service" && printf same || printf changed)" same "$app/$mode/$variant retains existing service"
}
runtime_hooks_main "$@"
