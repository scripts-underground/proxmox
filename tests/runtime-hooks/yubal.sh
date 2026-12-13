#!/usr/bin/env bash
# The real Bun invocation receives selected source and invocation-scoped Vite data.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/release-outcomes.sh"
app=yubal
release_components=(yubal)
release_repos=(guillevc/yubal)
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
  for log in requests downloads events services builds; do : > "$c/$log"; done
  systemctl() {
    printf '%s\n' "$*" >> "$c/services"
    printf 'service %s\n' "$*" >> "$c/events"
    case "$*" in
      'stop yubal') ;;
      'start yubal')
        cat /opt/yubal/web/dist/identity > "$c/started-consumer"
        cat /opt/yubal.env > "$c/started-config"
        ;;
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
  mkdir -p "$c/opt/yubal/web/dist" "$c/opt/yubal_data" "$c/opt/yubal_config" "$c/payloads/yubal/web"
  printf 'installed source\n' > "$c/opt/yubal/source-tag"
  printf 'installed build\n' > "$c/opt/yubal/web/dist/identity"
  printf 'yubal %s\n' "${release_tags[0]}" > "$c/payloads/yubal/source-tag"
  printf 'YUBAL_DATA=/opt/yubal_data\nYUBAL_CONFIG=/opt/yubal_config\nYUBAL_PORT=8000\n' > "$c/opt/yubal.env"
  printf 'operator music\n' > "$c/opt/yubal_data/retained"
  printf 'operator config\n' > "$c/opt/yubal_config/retained"
  cat > "$c/local/bin/bun" << 'SH'
#!/usr/bin/env bash
set -euo pipefail
yubal_compile() {
  [[ "$PWD" == /opt/yubal/web ]] || return 65
  local identity
  identity="$(cat ../source-tag)|${VITE_VERSION-unset}|${VITE_COMMIT_SHA-unset}|${VITE_IS_RELEASE-unset}"
  printf 'bun %s|%s\n' "$*" "$identity" >> "$APP_FIXTURE/builds"
  case "$*" in
    'install --frozen-lockfile') ;;
    'run build')
      printf 'build yubal\n' >> "$APP_FIXTURE/events"
      mkdir -p dist
      printf '%s\n' "$identity" > dist/identity
      ;;
    *) return 65 ;;
  esac
}
yubal_compile "$@"
SH
  cat > "$c/local/bin/uv" << 'SH'
#!/usr/bin/env bash
set -euo pipefail
yubal_dependencies() {
  [[ "$PWD" == /opt/yubal && "$*" == 'sync --package yubal-api --no-dev --frozen' ]] || return 65
  printf 'uv %s|%s|%s|%s|%s\n' "$*" "$(cat source-tag)" "${VITE_VERSION-unset}" "${VITE_COMMIT_SHA-unset}" "${VITE_IS_RELEASE-unset}" >> "$APP_FIXTURE/builds"
}
yubal_dependencies "$@"
SH
  chmod 0755 "$c/local/bin/bun" "$c/local/bin/uv"
  printf '[Service]\nWorkingDirectory=/opt/yubal\nEnvironmentFile=/opt/yubal.env\n' > "$c/etc/systemd/system/yubal.service"
  command cp "$c/opt/yubal.env" "$c/config-before"
  command cp "$c/etc/systemd/system/yubal.service" "$c/unit-before"
  command cp "$c/home/.yubal" "$c/marker-before"
}
yubal_state_assert() {
  check "$(cmp -s "$c/config-before" "$c/opt/yubal.env" && printf same || printf changed)" same "$app/$mode/$variant actual external environment retained"
  check "$(cmp -s "$c/unit-before" "$c/etc/systemd/system/yubal.service" && printf same || printf changed)" same "$app/$mode/$variant service unit retained"
  check "$(cat "$c/opt/yubal_data/retained")" 'operator music' "$app/$mode/$variant external media retained"
  check "$(cat "$c/opt/yubal_config/retained")" 'operator config' "$app/$mode/$variant external config retained"
}
yubal_selected_assert() {
  yubal_state_assert
  local tag=${release_tags[0]} version=${release_tags[0]#v}
  check "$(cat "$c/opt/yubal/source-tag")" "yubal $tag" "$app/$mode/$variant selected source bytes"
  check "$(cat "$c/opt/yubal/web/dist/identity")" "yubal $tag|$version|$version|true" "$app/$mode/$variant selected normalized Vite metadata and release flag reach build"
  check "$(cat "$c/started-consumer")" "yubal $tag|$version|$version|true" "$app/$mode/$variant service reads built selected metadata"
  check "$(cmp -s "$c/config-before" "$c/started-config" && printf same || printf changed)" same "$app/$mode/$variant service reads retained config"
  check "$(cat "$c/builds")" "$(printf 'bun install --frozen-lockfile|yubal %s|unset|unset|unset\nbun run build|yubal %s|%s|%s|true\nuv sync --package yubal-api --no-dev --frozen|yubal %s|unset|unset|unset' "$tag" "$tag" "$version" "$version" "$tag")" "$app/$mode/$variant build inputs are exported only to the real Bun build invocation"
  check "$(grep -E '^(service |build )' "$c/events")" "$(printf 'service stop yubal\nbuild yubal\nservice start yubal')" "$app/$mode/$variant stop/build/start order"
  check "$(cat "$c/home/.yubal")" "$version" "$app/$mode/$variant matching normalized marker"
  check "$(cat "$c/downloads")" "https://github.com/guillevc/yubal/archive/refs/tags/$tag.tar.gz" "$app/$mode/$variant exact selected archive"
  check "$(cat "$c/attempt-latest")" "$([[ -s "$c/app-pin" ]] || printf yubal)" "$app/$mode/$variant build never resolves a second latest or replaces pin"
  check "$(grep -cxF "https://api.github.com/repos/guillevc/yubal/releases/tags/$tag" "$c/requests" || true)" "$([[ -s "$c/app-pin" ]] && printf 2 || printf 1)" "$app/$mode/$variant deployment uses checked raw tag"
}
runtime_hooks_assert() {
  yubal_state_assert
  if [[ "$expected" == 0 && "$variant" != no-update ]]; then
    yubal_selected_assert
  else
    check "$(cat "$c/opt/yubal/source-tag")" 'installed source' "$app/$mode/$variant prior source unchanged"
    check "$(cat "$c/opt/yubal/web/dist/identity")" 'installed build' "$app/$mode/$variant prior build unchanged"
    check "$(cmp -s "$c/marker-before" "$c/home/.yubal" && printf same || printf changed)" same "$app/$mode/$variant marker unchanged"
    local log
    for log in downloads services builds; do check "$(stat -c %s "$c/$log")" 0 "$app/$mode/$variant no $log effects"; done
    if [[ "$expected" != 0 ]]; then
      check "$(cat "$c/state/$pending_key")" normal "$app/$mode/$variant error retains pending"
      check "$(grep -cE 'No update available|Updated successfully!' "$c/output" || true)" 0 "$app/$mode/$variant error is not a no-op"
    fi
  fi
  sha256sum "$c/local/sbin/update" > "$c/updater-before-retry"
}
runtime_hooks_retry_assert() {
  yubal_selected_assert
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/updater-before-retry")" "$app/$mode/$variant identical frozen retry command"
  check "$(grep -c 'redoing it' "$c/retry-output" || true)" 1 "$app/$mode/$variant fresh process consumes pending"
}
runtime_hooks_main "$@"
