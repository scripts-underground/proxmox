#!/usr/bin/env bash
# Selected source and v-prefixed VERSION/SHA cross the real pnpm build call.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/release-outcomes.sh"
app=wishlist
release_components=(wishlist)
release_repos=(cmintey/wishlist)
release_providers=(gh)
release_tags=(v2.0.0)
release_assets=(source.tar.gz)
release_formats=(tarball)
variants=(selected pinned no-update checker17 checker22 checker-one malformed)

runtime_hooks_model() {
  release_outcomes_model
  release_tags[0]=$(cat "$c/app-tag")
  var_appversion=$(cat "$c/app-pin")
  local log
  for log in requests downloads events services builds preparation; do : > "$c/$log"; done
  setup_nodejs() { printf 'node %s %s\n' "$NODE_VERSION" "$NODE_MODULE" >> "$c/preparation"; }
  systemctl() {
    printf '%s\n' "$*" >> "$c/services"
    printf 'service %s\n' "$*" >> "$c/events"
    case "$*" in
      'stop wishlist') ;;
      'start wishlist') /opt/wishlist/entrypoint.sh > "$c/started-consumer" ;;
      *) return 65 ;;
    esac
  }
}
runtime_hooks_setup() {
  release_tags=(v2.0.0)
  [[ "$variant" != pinned ]] || release_tags=(v1.8.0)
  release_outcomes_setup
  printf '%s\n' "${release_tags[0]}" > "$c/app-tag"
  : > "$c/app-pin"
  [[ "$variant" != pinned ]] || printf '%s\n' "${release_tags[0]}" > "$c/app-pin"
  mkdir -p "$c/opt/wishlist/"{uploads,data,build} "$c/payloads/wishlist/"{uploads,data}
  printf 'ORIGIN=http://operator.example\nNODE_ENV=production\n' > "$c/opt/wishlist/.env"
  printf 'operator image\n' > "$c/opt/wishlist/uploads/retained"
  printf 'operator database\n' > "$c/opt/wishlist/data/retained"
  printf 'installed source\n' > "$c/opt/wishlist/source-tag"
  printf 'installed build\n' > "$c/opt/wishlist/build/identity"
  release_outcomes_write_executable "$c/opt/wishlist/entrypoint.sh" 'installed consumer'
  printf 'wishlist %s\n' "${release_tags[0]}" > "$c/payloads/wishlist/source-tag"
  printf 'archive config\n' > "$c/payloads/wishlist/.env"
  printf 'archive image\n' > "$c/payloads/wishlist/uploads/retained"
  printf 'archive database\n' > "$c/payloads/wishlist/data/retained"
  printf '#!/usr/bin/env sh\ncat /usr/src/app/build/identity\n' > "$c/payloads/wishlist/entrypoint.sh"
  cat > "$c/local/bin/pnpm" << 'SH'
#!/usr/bin/env bash
set -euo pipefail
wishlist_compile() {
  [[ "$PWD" == /opt/wishlist ]] || return 65
  printf '%s|%s\n' "$*" "$(cat source-tag)" >> "$APP_FIXTURE/builds"
  case "$*" in
    'install --frozen-lockfile' | 'svelte-kit sync' | 'prisma generate' | 'prune --prod') ;;
    'run build')
      printf 'build wishlist\n' >> "$APP_FIXTURE/events"
      mkdir -p build
      printf '%s|%s|%s\n' "$(cat source-tag)" "$VERSION" "$SHA" > build/identity
      ;;
    *) return 65 ;;
  esac
}
wishlist_compile "$@"
SH
  chmod 0755 "$c/local/bin/pnpm"
  printf '[Service]\nWorkingDirectory=/opt/wishlist\nEnvironmentFile=/opt/wishlist/.env\n' > "$c/etc/systemd/system/wishlist.service"
  command cp "$c/home/.wishlist" "$c/marker-before"
  command cp "$c/etc/systemd/system/wishlist.service" "$c/unit-before"
}
wishlist_state_assert() {
  runtime_hooks_configuration_assert
  check "$(cat "$c/opt/wishlist/uploads/retained")" 'operator image' "$app/$mode/$variant upload retained through actual backup/restore"
  check "$(cat "$c/opt/wishlist/data/retained")" 'operator database' "$app/$mode/$variant data retained through actual backup/restore"
  check "$(cmp -s "$c/unit-before" "$c/etc/systemd/system/wishlist.service" && printf same || printf changed)" same "$app/$mode/$variant service unit retained"
}
wishlist_selected_assert() {
  wishlist_state_assert
  local tag=${release_tags[0]} value="v${release_tags[0]#v}"
  check "$(cat "$c/opt/wishlist/source-tag")" "wishlist $tag" "$app/$mode/$variant selected source bytes"
  check "$(cat "$c/opt/wishlist/build/identity")" "wishlist $tag|$value|$value" "$app/$mode/$variant selected normalized VERSION and SHA retain v prefix at build"
  check "$(cat "$c/started-consumer")" "wishlist $tag|$value|$value" "$app/$mode/$variant rewritten entrypoint consumes built identity"
  check "$(cat "$c/builds")" "$(printf '%s|wishlist %s\n' 'install --frozen-lockfile' "$tag" 'svelte-kit sync' "$tag" 'prisma generate' "$tag" 'run build' "$tag" 'prune --prod' "$tag")" "$app/$mode/$variant selected source reaches complete pnpm sequence"
  check "$(cat "$c/preparation")" 'node 24 pnpm@11' "$app/$mode/$variant existing Node setup retained"
  check "$(grep -E '^(service |build )' "$c/events")" "$(printf 'service stop wishlist\nbuild wishlist\nservice start wishlist')" "$app/$mode/$variant stop/build/start order"
  check "$(cat "$c/home/.wishlist")" "${tag#v}" "$app/$mode/$variant selected normalized marker"
  check "$(cat "$c/downloads")" "https://github.com/cmintey/wishlist/archive/refs/tags/$tag.tar.gz" "$app/$mode/$variant exact selected archive"
  check "$(cat "$c/attempt-latest")" "$([[ -s "$c/app-pin" ]] || printf wishlist)" "$app/$mode/$variant build never resolves a second latest or replaces pin"
  check "$(grep -cxF "https://api.github.com/repos/cmintey/wishlist/releases/tags/$tag" "$c/requests" || true)" "$([[ -s "$c/app-pin" ]] && printf 2 || printf 1)" "$app/$mode/$variant deployment uses checked raw tag"
  check "$(test -e "$c/opt/wishlist.backup" && printf retained || printf retired)" retired "$app/$mode/$variant completed backup retired by owner"
}
runtime_hooks_assert() {
  wishlist_state_assert
  if [[ "$expected" == 0 && "$variant" != no-update ]]; then
    wishlist_selected_assert
  else
    check "$(cat "$c/opt/wishlist/source-tag")" 'installed source' "$app/$mode/$variant prior source unchanged"
    check "$(cat "$c/opt/wishlist/build/identity")" 'installed build' "$app/$mode/$variant prior build unchanged"
    check "$("$c/opt/wishlist/entrypoint.sh")" 'installed consumer' "$app/$mode/$variant prior entrypoint unchanged"
    check "$(cmp -s "$c/marker-before" "$c/home/.wishlist" && printf same || printf changed)" same "$app/$mode/$variant marker unchanged"
    local log
    for log in downloads services builds preparation; do check "$(stat -c %s "$c/$log")" 0 "$app/$mode/$variant no $log effects"; done
    if [[ "$expected" != 0 ]]; then
      check "$(cat "$c/state/$pending_key")" normal "$app/$mode/$variant error retains pending"
      check "$(grep -cE 'No update available|Updated successfully!' "$c/output" || true)" 0 "$app/$mode/$variant error is not a no-op"
    fi
  fi
  sha256sum "$c/local/sbin/update" > "$c/updater-before-retry"
}
runtime_hooks_retry_assert() {
  wishlist_selected_assert
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/updater-before-retry")" "$app/$mode/$variant identical frozen retry command"
  check "$(grep -c 'redoing it' "$c/retry-output" || true)" 1 "$app/$mode/$variant fresh process consumes pending"
}
runtime_hooks_main "$@"
