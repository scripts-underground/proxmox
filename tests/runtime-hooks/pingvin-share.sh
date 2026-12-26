#!/usr/bin/env bash
# Cold updater: shares, database, settings and logos survive; both servers are rebuilt.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/kept-state.sh"
app=pingvin-share
kept_root=/opt/pingvin-share
release_executable=/opt/pingvin-share/run-fixture
kept_paths=(config.yaml data/pingvin-share.db data/uploads/shares/one/file.bin backend/data/pingvin-share.db backend/prisma/data/pingvin-share.db frontend/public/img/logo.png)
unshipped_paths=(operator-files/note.txt)
replaced_paths=(backend/package.json frontend/package.json)
release_components=(pingvin-share)
release_repos=(stonith404/pingvin-share)
release_providers=(gh)
release_tags=(v2.0.0)
release_assets=(unused.tar.gz)
release_formats=(tarball)
variants+=(old-service changed-old-service)
pingvin_old_env=$'DATABASE_URL=file:./data/pingvin-share.db\nPORT=80'

# The literal unit older versions of the script wrote.
pingvin_old_unit() {
  printf '%s\n' '[Unit]' 'Description=Pingvin Share' 'After=network.target' '' '[Service]' 'Type=simple' 'User=root' \
    'WorkingDirectory=/opt/pingvin-share' 'EnvironmentFile=/opt/pingvin-share/.env' \
    'ExecStart=/usr/bin/node /opt/pingvin-share/backend/dist/main.js' 'Restart=always' 'RestartSec=5' '' \
    '[Install]' 'WantedBy=multi-user.target'
}

runtime_hooks_model() { kept_state_build_model; }
eval "$(declare -f runtime_hooks_expected | sed '1s/runtime_hooks_expected/pingvin_release_expected/')"
runtime_hooks_expected() {
  pingvin_release_expected
  [[ "$variant" != changed-old-service ]] || expected=65
}
# The operator merges the unit before updating again.
runtime_hooks_retry_needed() {
  [[ "$role" == update && "$expected" != 0 ]] || return 1
  [[ "$variant" != changed-old-service ]] ||
    sed -i -e 's|^WorkingDirectory=.*|WorkingDirectory=/opt/pingvin-share/frontend|' -e 's|^ExecStart=.*|ExecStart=/usr/bin/npm run start|' \
      "$c/etc/systemd/system/pingvin-share.service"
}
kept_state_build() {
  [[ "$*" == 'npm run build' ]] || return 0
  case "$PWD" in
    */backend) mkdir -p dist/src && : > dist/src/main.js ;;
    */frontend) mkdir -p .next && : > .next/BUILD_ID ;;
    *) return 65 ;;
  esac
}
eval "$(declare -f runtime_hooks_setup | sed '1s/runtime_hooks_setup/pingvin_kept_setup/')"
runtime_hooks_setup() {
  pingvin_kept_setup
  local units="$c/etc/systemd/system"
  mkdir -p "$c/etc/caddy" "$c$kept_root/backend/src"
  printf 'removed upstream\n' > "$c$kept_root/backend/src/stale.ts"
  printf 'operator proxy\n' > "$c/etc/caddy/Caddyfile"
  if [[ "$variant" == *old-service ]]; then
    printf '%s\n' "$pingvin_old_env" > "$c$kept_root/.env"
    pingvin_old_unit > "$units/pingvin-share.service"
    [[ "$variant" == old-service ]] ||
      sed -i -e 's/^User=root$/User=operator/' -e '1i # The frontend is reached through Caddy' "$units/pingvin-share.service"
  else
    printf '# operator unit\n' > "$units/pingvin-share.service"
    printf 'DATABASE_URL=file:/srv/operator.db\n' > "$c$kept_root/.env"
    printf '# operator unit\n' > "$units/pingvin-share-backend.service"
  fi
  command cp "$units/pingvin-share.service" "$c/unit-before"
}
pingvin_updated_assert() {
  local env="$c$kept_root/.env" units="$c/etc/systemd/system" root=$kept_root
  check "$(cat "$c/builds")" "$(printf '%s\n' "$root/backend|npm ci --include=dev" "$root/backend|npx prisma generate" "$root/backend|npm run build" "$root/frontend|npm ci --include=dev" "$root/frontend|npm run build")" "$app/$mode/$variant builds both packages in order"
  check "$(test -e "$c$root/backend/src/stale.ts" && printf present || printf removed)" removed "$app/$mode/$variant stale release source removed"
  if [[ "$variant" == old-service ]]; then
    check "$(grep -c '^DATABASE_URL=file:/opt/pingvin-share/data/pingvin-share.db?connection_limit=1$' "$env")" 1 "$app/$mode/$variant broken stock settings replaced"
    check "$(grep '^ExecStart=' "$units/pingvin-share-backend.service")" 'ExecStart=/usr/bin/npm run prod' "$app/$mode/$variant backend service created"
    check "$(grep -c 'reverse_proxy' "$c/etc/caddy/Caddyfile")" 2 "$app/$mode/$variant proxy routes the interface and API"
  else
    check "$(cat "$env")" 'DATABASE_URL=file:/srv/operator.db' "$app/$mode/$variant settings unchanged"
    check "$(cat "$c/etc/caddy/Caddyfile")" 'operator proxy' "$app/$mode/$variant proxy unchanged"
    check "$(cat "$units/pingvin-share-backend.service")" '# operator unit' "$app/$mode/$variant units unchanged"
  fi
  if [[ "$variant" == old-service ]]; then
    check "$(grep '^ExecStart=' "$units/pingvin-share.service")" 'ExecStart=/usr/bin/npm run start' "$app/$mode/$variant old unit now runs the web interface"
  else
    check "$(cmp -s "$c/unit-before" "$units/pingvin-share.service" && printf same || printf changed)" same "$app/$mode/$variant operator's unit untouched"
  fi
}
eval "$(declare -f runtime_hooks_assert | sed '1s/runtime_hooks_assert/pingvin_kept_assert/')"
runtime_hooks_assert() {
  pingvin_kept_assert
  if [[ "$variant" == changed-old-service ]]; then
    check "$(cmp -s "$c/unit-before" "$c/etc/systemd/system/pingvin-share.service" && printf same || printf changed)" same "$app/$mode/$variant operator's unit untouched"
    check "$(grep -c '^WorkingDirectory=/opt/pingvin-share/frontend$' "$c/output")" 1 "$app/$mode/$variant prints the unit to merge into"
    check "$(test -e "$c/etc/systemd/system/pingvin-share-backend.service" && printf present || printf absent)" absent "$app/$mode/$variant starts no second backend"
  fi
  check "$(grep -q 'has your own changes' "$c/output" && printf yes || printf no)" "$([[ "$variant" == changed-old-service ]] && printf yes || printf no)" "$app/$mode/$variant reports only a changed old unit"
  [[ "$expected" != 0 || "$variant" == no-update ]] || pingvin_updated_assert
}
runtime_hooks_main "$@"
