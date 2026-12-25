#!/usr/bin/env bash
# Cold updater: notes, uploads and settings survive; an old broken unit is replaced.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/kept-state.sh"
app=hedgedoc
kept_root=/opt/hedgedoc
release_executable=/opt/hedgedoc/app.js
kept_paths=(.env data/database.sqlite data/database.sqlite-wal public/uploads/image.png)
unshipped_paths=(backups/notes.sql public/custom.css)
replaced_paths=(package.json public/build/index.js)
release_components=(hedgedoc)
release_repos=(hedgedoc/hedgedoc)
release_providers=(gh)
release_tags=(v2.0.0)
release_assets=(hedgedoc-2.0.0.tar.gz)
release_formats=(prebuild)
variants+=(old-unit changed-unit no-config)

# The literal unit older versions of the script wrote.
hedgedoc_old_unit() {
  printf '%s\n' '[Unit]' 'Description=HedgeDoc' 'After=network.target' '' '[Service]' 'Type=simple' 'User=root' \
    'WorkingDirectory=/opt/hedgedoc' 'Environment=NEXT_PUBLIC_USE_MOCK_API=false' \
    'Environment=HD_DATABASE_URL=sqlite:///opt/hedgedoc/data/database.sqlite' \
    'ExecStart=/opt/hedgedoc/node_modules/.bin/next start -p 80' 'Restart=always' 'RestartSec=5' '' \
    '[Install]' 'WantedBy=multi-user.target'
}

runtime_hooks_model() { kept_state_build_model; }
eval "$(declare -f runtime_hooks_setup | sed '1s/runtime_hooks_setup/hedgedoc_kept_setup/')"
runtime_hooks_setup() {
  hedgedoc_kept_setup
  local unit="$c/etc/systemd/system/hedgedoc.service"
  case "$variant" in
    old-unit) hedgedoc_old_unit > "$unit" ;;
    changed-unit) hedgedoc_old_unit | sed 's/^User=root$/User=operator/' > "$unit" ;;
    *) printf '[Service]\n# was /opt/hedgedoc/node_modules/.bin/next\nExecStart=/usr/bin/node /opt/hedgedoc/app.js\n' > "$unit" ;;
  esac
  command cp "$unit" "$c/unit-before"
  [[ "$variant" == no-config ]] || printf '{"production":{"domain":"operator.example"}}\n' > "$c$kept_root/config.json"
  printf '{"production":{"domain":"release default"}}\n' > "$c/payloads/hedgedoc/config.json.example"
}
hedgedoc_updated_assert() {
  local unit="$c/etc/systemd/system/hedgedoc.service" config="$c$kept_root/config.json"
  check "$(cat "$c/builds")" "$kept_root|corepack yarn workspaces focus --production" "$app/$mode/$variant installs production packages only"
  if [[ "$variant" == old-unit ]]; then
    check "$(grep '^ExecStart=' "$unit")" 'ExecStart=/usr/bin/node /opt/hedgedoc/app.js' "$app/$mode/$variant old unit now starts HedgeDoc"
    check "$(grep -c '^Environment=CMD_PORT=80$' "$unit")" 1 "$app/$mode/$variant keeps port 80"
  else
    check "$(cmp -s "$c/unit-before" "$unit" && printf same || printf changed)" same "$app/$mode/$variant operator's unit untouched"
  fi
  check "$(grep -q 'has your own changes' "$c/output" && printf yes || printf no)" "$([[ "$variant" == changed-unit ]] && printf yes || printf no)" "$app/$mode/$variant reports only a changed old unit"
  if [[ "$variant" == no-config ]]; then
    check "$(stat -c %a "$config")" 600 "$app/$mode/$variant generated configuration is private"
    check "$(command jq -r '.production.db.storage' "$config")" /opt/hedgedoc/data/database.sqlite "$app/$mode/$variant uses the existing database"
    check "$(command jq -r '.production.sessionSecret | test("^[0-9a-f]{128}$")' "$config")" true "$app/$mode/$variant generates a session secret"
  else
    check "$(cat "$config")" '{"production":{"domain":"operator.example"}}' "$app/$mode/$variant configuration unchanged"
  fi
}
eval "$(declare -f runtime_hooks_assert | sed '1s/runtime_hooks_assert/hedgedoc_kept_assert/')"
runtime_hooks_assert() {
  hedgedoc_kept_assert
  [[ "$expected" != 0 || "$variant" == no-update ]] || hedgedoc_updated_assert
}
runtime_hooks_main "$@"
