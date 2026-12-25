#!/usr/bin/env bash
# A nested optional checker must not overwrite the main app's captured selection.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/release-outcomes.sh"
app=shelfmark
release_components=(shelfmark flaresolverr)
release_repos=(calibrain/shelfmark FlareSolverr/FlareSolverr)
release_providers=(gh gh)
release_tags=(v2.0.0 v3.0.0)
release_assets=(source.tar.gz flaresolverr_linux_x64.tar.gz)
release_formats=(tarball prebuild)
variants=(selected no-update dependency-current service-absent main17 main22 dependency17 dependency22)

runtime_hooks_variant() {
  case "$variant" in main17 | dependency17) fault=checker17 ;; main22 | dependency22) fault=checker22 ;; esac
}
runtime_hooks_model() {
  release_outcomes_model
  setup_nodejs() { printf 'node %s\n' "$NODE_VERSION" >> "$c/preparation"; }
  setup_uv() { printf 'python %s\n' "$PYTHON_VERSION" >> "$c/preparation"; }
  apt() { printf 'apt %s\n' "$*" >> "$c/builds"; }
  npm() {
    printf 'npm %s|%s\n' "$*" "$(cat /opt/shelfmark/source-tag)" >> "$c/builds"
    if [[ "$*" == 'run build' ]]; then
      mkdir -p dist
      cat /opt/shelfmark/source-tag > dist/index.html
    fi
    return 0
  }
  uv() {
    printf 'uv %s|%s\n' "$*" "$(cat /opt/shelfmark/source-tag)" >> "$c/builds"
    if [[ "$1" == venv ]]; then
      mkdir -p venv/bin
      printf ':\n' > venv/bin/activate
    fi
    return 0
  }
  systemctl() {
    printf '%s\n' "$*" >> "$c/services"
    printf 'service %s\n' "$*" >> "$c/events"
    case "$1" in
      start) cat "/opt/${!#}/source-tag" >> "$c/start-consumers" ;;
      stop) ;;
      *) return 65 ;;
    esac
  }
}
runtime_hooks_setup() {
  release_outcomes_setup
  local index component
  for log in preparation builds start-consumers; do : > "$c/$log"; done
  for index in "${!release_components[@]}"; do
    component=${release_components[index]}
    printf 'installed %s\n' "$component" > "$c/opt/$component/source-tag"
    printf '%s %s\n' "$component" "${release_tags[index]}" > "$c/payloads/$component/source-tag"
    command cp "$c/opt/$component/source-tag" "$c/$component-before"
  done
  mkdir -p "$c/etc/shelfmark" "$c/payloads/shelfmark/src/frontend"
  printf 'RELEASE_VERSION=1.0.0\n_BYPASS=false\nBYPASSER=false\nOPERATOR=retained\n' > "$c/etc/shelfmark/.env"
  command cp "$c/etc/shelfmark/.env" "$c/config-before"
  printf 'operator start script\n' > "$c/opt/shelfmark/start.sh"
  [[ "$variant" == service-absent ]] || printf '[Service]\n' > "$c/etc/systemd/system/flaresolverr.service"
  [[ "$variant" != dependency-current ]] || printf '3.0.0\n' > "$c/home/.flaresolverr"
  case "$variant" in dependency17 | dependency22) printf 'flaresolverr\n' > "$c/fault-component" ;; esac
  for component in "${release_components[@]}"; do command cp "$c/home/.$component" "$c/$component-marker-before"; done
}

shelfmark_selected_assert() {
  check "$(cat "$c/opt/shelfmark/source-tag")" 'shelfmark v2.0.0' "$app/$mode/$variant main selected bytes survive nested check"
  check "$(cat "$c/opt/shelfmark/frontend-dist/index.html")" 'shelfmark v2.0.0' "$app/$mode/$variant frontend consumer builds selected main source"
  check "$(cat "$c/home/.shelfmark")" 2.0.0 "$app/$mode/$variant main marker uses its own version"
  check "$(grep '^RELEASE_VERSION=' "$c/etc/shelfmark/.env")" RELEASE_VERSION=2.0.0 "$app/$mode/$variant config derives from selected main deployment"
  check "$(grep -c '/archive/refs/tags/v3.0.0' "$c/downloads" || true)" 0 "$app/$mode/$variant dependency tag never becomes main source"
  check "$(grep -c 'v9.0.0' "$c/downloads" || true)" 0 "$app/$mode/$variant moving latest never deployed"
}
runtime_hooks_assert() {
  local dependency_requests=1
  case "$variant" in no-update | service-absent | main17 | main22) dependency_requests=0 ;; dependency17 | dependency22) dependency_requests=3 ;; esac
  check "$(grep -cF 'FlareSolverr/FlareSolverr/releases/latest' "$c/requests" || true)" "$dependency_requests" "$app/$mode/$variant due/service predicates gate nested checker"
  check "$(cat "$c/preparation")" "$(printf 'node 24\npython 3.14')" "$app/$mode/$variant existing pre-check runtime preparation retained"
  check "$(cat "$c/opt/shelfmark/start.sh")" 'operator start script' "$app/$mode/$variant keeps start script"
  check "$(grep '^OPERATOR=' "$c/etc/shelfmark/.env")" OPERATOR=retained "$app/$mode/$variant retains independent setting"
  if [[ "$expected" == 0 && "$variant" != no-update ]]; then
    shelfmark_selected_assert
    if [[ "$variant" == selected ]]; then
      check "$(cat "$c/start-consumers")" "$(printf 'flaresolverr v3.0.0\nshelfmark v2.0.0')" "$app/$mode/$variant each service consumes its own selected release"
      check "$(awk '/^download .*shelfmark/ {print seen ? "ordered" : "early"; exit} /^service start flaresolverr$/ {seen=1}' "$c/events")" ordered "$app/$mode/$variant nested dependency completes before main deployment"
    else
      check "$(cat "$c/opt/flaresolverr/source-tag")" 'installed flaresolverr' "$app/$mode/$variant skipped/current dependency unchanged"
      check "$(cat "$c/start-consumers")" 'shelfmark v2.0.0' "$app/$mode/$variant only main service starts"
    fi
  else
    local component
    for component in "${release_components[@]}"; do
      check "$(cmp -s "$c/$component-before" "$c/opt/$component/source-tag" && printf same || printf changed)" same "$app/$mode/$variant $component runtime unchanged"
      check "$(cmp -s "$c/$component-marker-before" "$c/home/.$component" && printf same || printf changed)" same "$app/$mode/$variant $component marker unchanged"
    done
    check "$(cmp -s "$c/config-before" "$c/etc/shelfmark/.env" && printf same || printf changed)" same "$app/$mode/$variant lookup failure/no-op preserves config"
    check "$(stat -c %s "$c/downloads")" 0 "$app/$mode/$variant no publication"
    check "$(stat -c %s "$c/builds")" 0 "$app/$mode/$variant no later build"
    case "$variant" in
      dependency17 | dependency22) check "$(cat "$c/services")" 'stop shelfmark' "$app/$mode/$variant preserves earlier stop but never starts after dependency failure" ;;
      *) check "$(stat -c %s "$c/services")" 0 "$app/$mode/$variant no service effects" ;;
    esac
  fi
  sha256sum "$c/local/sbin/update" > "$c/updater-before-retry"
}
runtime_hooks_retry_assert() {
  shelfmark_selected_assert
  check "$(cat "$c/attempt-latest")" "$(printf 'shelfmark\nflaresolverr')" "$app/$mode/$variant fresh retry reselects components independently"
  check "$(cat "$c/start-consumers")" "$(printf 'flaresolverr v3.0.0\nshelfmark v2.0.0')" "$app/$mode/$variant retry reaches both selected consumers"
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/updater-before-retry")" "$app/$mode/$variant retry uses frozen updater"
  check "$(grep -c 'redoing it' "$c/retry-output" || true)" 1 "$app/$mode/$variant fresh retry consumes pending"
}
runtime_hooks_main "$@"
