#!/usr/bin/env bash
# Tag-only LibreChat and independent release-based RAG preserve ordered outcomes.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/release-outcomes.sh"
app=librechat
release_components=(librechat rag-api)
release_repos=(danny-avila/LibreChat danny-avila/rag_api)
release_providers=(gh-tag gh)
release_tags=(v2.0.0 v3.0.0)
release_assets=(source.tar.gz source.tar.gz)
release_formats=(tarball tarball)
variants=(selected no-update first-current second-current checker17 checker22 checker-one malformed second17 second22)

runtime_hooks_variant() {
  case "$variant" in
    checker17 | second17) fault=checker17 ;;
    checker22 | second22) fault=checker22 ;;
    checker-one | malformed) fault=$variant ;;
  esac
}
librechat_observe_selection() {
  printf 'selected=%s\n' "${CHECK_UPDATE_RELEASE-unset}" > "$c/terminal-selection"
}
runtime_hooks_model() {
  release_outcomes_model
  # Order is asserted per invocation; a failed first attempt also asks for RAG.
  : > "$c/events"
  CHECK_UPDATE_RELEASE=stale
  cleanup_lxc() { librechat_observe_selection; }
  ensure_log_on_host() { librechat_observe_selection; }
  npm() {
    printf 'npm %s|%s\n' "$*" "$(cat /opt/librechat/source-tag)" >> "$c/builds"
    if [[ "$*" == 'run frontend' ]]; then
      mkdir -p client/dist
      cat /opt/librechat/source-tag > client/dist/index.html
    fi
    return 0
  }
  systemctl() {
    printf '%s\n' "$*" >> "$c/services"
    printf 'service %s\n' "$*" >> "$c/events"
    local service action=$1
    shift
    case "$action" in
      start)
        for service in "$@"; do
          case "$service" in
            librechat) cat /opt/librechat/client/dist/index.html >> "$c/start-consumers" ;;
            rag-api) cat /opt/rag-api/source-tag >> "$c/start-consumers" ;;
            *) return 65 ;;
          esac
        done
        ;;
      stop) ;;
      *) return 65 ;;
    esac
  }
}
runtime_hooks_setup() {
  release_outcomes_setup
  local index component
  for log in builds start-consumers; do : > "$c/$log"; done
  for index in "${!release_components[@]}"; do
    component=${release_components[index]}
    printf 'installed %s\n' "$component" > "$c/opt/$component/source-tag"
    printf '%s %s\n' "$component" "${release_tags[index]}" > "$c/payloads/$component/source-tag"
    printf 'OPERATOR=%s\n' "$component" > "$c/opt/$component/.env"
    printf 'INCOMING=default\n' > "$c/payloads/$component/.env"
    command cp "$c/opt/$component/.env" "$c/$component-config-before"
  done
  mkdir -p "$c/opt/librechat/client/dist" "$c/payloads/rag-api/.venv/bin"
  printf 'installed frontend\n' > "$c/opt/librechat/client/dist/index.html"
  printf 'controlled dependencies\n' > "$c/payloads/rag-api/requirements.lite.txt"
  cat > "$c/payloads/rag-api/.venv/bin/pip" << 'SH'
#!/usr/bin/env bash
set -euo pipefail
rag_dependencies() {
  [[ "$*" == 'install -r requirements.lite.txt' ]] || return 65
  printf 'pip %s|%s\n' "$*" "$(cat source-tag)" >> "$APP_FIXTURE/builds"
}
rag_dependencies "$@"
SH
  chmod 0755 "$c/payloads/rag-api/.venv/bin/pip"
  case "$variant" in first-current | second17 | second22) printf 'v2.0.0\n' > "$c/home/.librechat" ;; esac
  [[ "$variant" != second-current ]] || printf '3.0.0\n' > "$c/home/.rag-api"
  case "$variant" in second17 | second22) printf 'rag-api\n' > "$c/fault-component" ;; esac
  for component in "${release_components[@]}"; do command cp "$c/home/.$component" "$c/$component-marker-before"; done
}
librechat_component_assert() {
  local index=$1 published=$2 component tag marker
  component=${release_components[index]} tag=${release_tags[index]} marker=${release_tags[index]}
  [[ "$index" == 0 ]] || marker=${marker#v}
  if [[ "$published" == yes ]]; then
    check "$(cat "$c/opt/$component/source-tag")" "$component $tag" "$app/$mode/$variant $component selected source"
    check "$(cat "$c/home/.$component")" "$marker" "$app/$mode/$variant $component own marker semantics"
    check "$(grep -cxF "https://github.com/${release_repos[index]}/archive/refs/tags/$tag.tar.gz" "$c/downloads" || true)" 1 "$app/$mode/$variant $component exact selected archive"
    check "$(grep -cxF "$component $tag" "$c/start-consumers" || true)" 1 "$app/$mode/$variant $component selected consumer started"
    if [[ "$index" == 0 ]]; then
      check "$(grep -cxF "npm run frontend|$component $tag" "$c/builds" || true)" 1 "$app/$mode/$variant frontend compiler reads selected tag"
    else
      check "$(grep -cxF "pip install -r requirements.lite.txt|$component $tag" "$c/builds" || true)" 1 "$app/$mode/$variant dependency consumer reads independent selected source"
    fi
  else
    check "$(cat "$c/opt/$component/source-tag")" "installed $component" "$app/$mode/$variant $component source unchanged"
    check "$(cmp -s "$c/home/.$component" "$c/$component-marker-before" && printf same || printf changed)" same "$app/$mode/$variant $component marker unchanged"
  fi
  check "$(cmp -s "$c/opt/$component/.env" "$c/$component-config-before" && printf same || printf changed)" same "$app/$mode/$variant $component config retained"
}
librechat_selected_assert() {
  librechat_component_assert 0 yes
  librechat_component_assert 1 yes
  check "$(cat "$c/attempt-latest")" "$(printf 'librechat\nrag-api')" "$app/$mode/$variant independent latest selections exactly once"
  check "$(cat "$c/start-consumers")" "$(printf 'installed rag-api\nlibrechat v2.0.0\nrag-api v3.0.0')" "$app/$mode/$variant services consume their own components in order"
  check "$(awk '/^request rag-api$/ {print seen ? "ordered" : "early"; exit} /^service start rag-api librechat$/ {seen=1}' "$c/events")" ordered "$app/$mode/$variant first branch completes before RAG check"
  check "$(cat "$c/terminal-selection")" selected=v3.0.0 "$app/$mode/$variant independent second release owns final selection"
}
runtime_hooks_assert() {
  local first=no second=no second_requests=1 log
  case "$variant" in selected | second-current) first=yes ;; esac
  case "$variant" in selected | first-current) second=yes ;; esac
  case "$variant" in checker* | malformed) second_requests=0 ;; second17 | second22) second_requests=3 ;; esac
  librechat_component_assert 0 "$first"
  librechat_component_assert 1 "$second"
  check "$(grep -cF 'danny-avila/rag_api/releases/latest' "$c/requests" || true)" "$second_requests" "$app/$mode/$variant first tag error/no-op gates independent checker"
  check "$(grep -cF '/git/matching-refs/tags/v' "$c/requests" || true)" "$(case "$variant" in checker17 | checker22 | checker-one) printf 3 ;; *) printf 1 ;; esac)" "$app/$mode/$variant real literal-prefix tag enumeration"
  check "$(grep -c 'v9.0.0' "$c/downloads" || true)" 0 "$app/$mode/$variant moving latest not deployed"
  if [[ "$variant" == selected ]]; then librechat_selected_assert; fi
  if [[ "$first" == no && "$second" == no ]]; then
    check "$(cat "$c/terminal-selection")" selected= "$app/$mode/$variant stale selection cleared"
    for log in downloads services builds; do check "$(stat -c %s "$c/$log")" 0 "$app/$mode/$variant no $log effects"; done
  fi
  if [[ "$expected" != 0 ]]; then check "$(cat "$c/state/$pending_key")" normal "$app/$mode/$variant exact error retains pending"; fi
  sha256sum "$c/local/sbin/update" > "$c/updater-before-retry"
}
runtime_hooks_retry_assert() {
  librechat_selected_assert
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/updater-before-retry")" "$app/$mode/$variant retry uses identical frozen command"
  check "$(grep -c 'redoing it' "$c/retry-output" || true)" 1 "$app/$mode/$variant fresh retry admits real pending"
}
runtime_hooks_main "$@"
