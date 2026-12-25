#!/usr/bin/env bash
# Cold updater: the library and settings survive the move from web/ to applications/web/.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/kept-state.sh"
app=storyteller
kept_root=/opt/storyteller
storyteller_runtime=/opt/storyteller/applications/web/.next/standalone/applications/web
release_executable=$storyteller_runtime/server.js
kept_paths=(.env data/storyteller.db data/storyteller.db-wal data/assets/book/text.epub)
unshipped_paths=(books/in-app-library/volume.m4b web/.next/standalone/web/relative.db)
replaced_paths=(package.json docker-scripts/reset-password.sh scripts/existing.sh applications/web/package.json applications/web/public/icon.png applications/web/migrations/1.sql libraries/align/prebuilds/linux-x64/align.node libraries/align/prebuilds/linux-arm64/align.node)
release_components=(storyteller)
release_repos=(storyteller-platform/storyteller)
release_providers=(gl)
release_tags=(web-v2.15.0)
release_assets=(unused.tar.gz)
release_formats=(tarball)
variants+=(old-layout changed-old-layout)

# The literal unit older versions of the script wrote.
storyteller_old_unit() {
  printf '%s\n' '[Unit]' 'Description=Storyteller' 'After=network.target' '' '[Service]' 'Type=simple' 'User=root' \
    'WorkingDirectory=/opt/storyteller/web/.next/standalone/web' 'EnvironmentFile=/opt/storyteller/.env' \
    'ExecStart=/usr/bin/node --enable-source-maps server.js' 'Restart=on-failure' 'RestartSec=5' '' \
    '[Install]' 'WantedBy=multi-user.target'
}

runtime_hooks_model() { kept_state_build_model; }
kept_state_build() {
  local web=applications/web path
  case "$*" in
    'corepack yarn install --immutable')
      for path in @echogarden/icu-segmentation-wasm/wasm/icu.wasm @parcel/watcher/index.js kuromoji/dict/base.dat; do
        mkdir -p "$(dirname "node_modules/$path")"
        printf 'package %s\n' "$path" > "node_modules/$path"
      done
      ;;
    'corepack yarn workspaces '*)
      mkdir -p "$web/.next/standalone/applications/web" "$web/sqlite"
      command cp server.js "$web/.next/standalone/applications/web/server.js"
      printf 'extension\n' > "$web/sqlite/uuid.c.so"
      for path in .next/static/chunk.js work-dist/worker.mjs file-write-dist/fileWriteWorker.mjs; do
        mkdir -p "$(dirname "$web/$path")"
        printf 'built %s\n' "$path" > "$web/$path"
      done
      ;;
  esac
}
eval "$(declare -f runtime_hooks_setup | sed '1s/runtime_hooks_setup/storyteller_kept_setup/')"
runtime_hooks_setup() {
  storyteller_kept_setup
  local unit="$c/etc/systemd/system/storyteller.service"
  case "$variant" in
    old-layout) storyteller_old_unit > "$unit" ;;
    changed-old-layout) storyteller_old_unit | sed 's/^User=root$/User=operator/' > "$unit" ;;
    *) printf '[Service]\n# operator unit\nWorkingDirectory=%s\n' "$storyteller_runtime" > "$unit" ;;
  esac
  command cp "$unit" "$c/unit-before"
}
storyteller_updated_assert() {
  local runtime="$c$storyteller_runtime" standalone="$c/opt/storyteller/applications/web/.next/standalone" unit="$c/etc/systemd/system/storyteller.service" platform=linux-x64 path
  [[ "$(uname -m)" != aarch64 ]] || platform=linux-arm64
  for path in public/icon.png .next/static/chunk.js migrations/1.sql work-dist/worker.mjs work-dist/icu.wasm file-write-dist/fileWriteWorker.mjs sqlite/uuid.c.so scripts/reset-password.sh scripts/existing.sh "work-dist/@storyteller-platform/align/prebuilds/$platform/align.node"; do
    check "$(test -s "$runtime/$path" && printf present || printf missing)" present "$app/$mode/$variant server directory has $path"
  done
  for path in @parcel/watcher/index.js kuromoji/dict/base.dat; do
    check "$(test -s "$standalone/node_modules/$path" && printf present || printf missing)" present "$app/$mode/$variant server packages have $path"
  done
  check "$(readlink "$runtime/.env")" /opt/storyteller/.env "$app/$mode/$variant server reads the kept settings"
  check "$(grep -c 'ghost-story/dist/cli/bin.js install model tiny.en$' "$c/builds")" 1 "$app/$mode/$variant speech model installed"
  if [[ "$variant" == old-layout ]]; then
    check "$(grep '^WorkingDirectory=' "$unit")" "WorkingDirectory=$storyteller_runtime" "$app/$mode/$variant service runs the current layout"
  else
    check "$(cmp -s "$c/unit-before" "$unit" && printf same || printf changed)" same "$app/$mode/$variant operator's unit untouched"
  fi
  check "$(grep -q 'has your own changes' "$c/output" && printf yes || printf no)" "$([[ "$variant" == changed-old-layout ]] && printf yes || printf no)" "$app/$mode/$variant reports only a changed old unit"
}
eval "$(declare -f runtime_hooks_assert | sed '1s/runtime_hooks_assert/storyteller_kept_assert/')"
runtime_hooks_assert() {
  storyteller_kept_assert
  [[ "$expected" != 0 || "$variant" == no-update ]] || storyteller_updated_assert
}
runtime_hooks_main "$@"
