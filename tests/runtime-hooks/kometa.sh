#!/usr/bin/env bash
# Directory-gated sequential components use independent real selections.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/release-outcomes.sh"
app=kometa
release_components=(kometa kometa-quickstart)
release_repos=(Kometa-Team/Kometa Kometa-Team/Quickstart)
release_providers=(gh gh)
release_tags=(v2.0.0 v3.0.0)
release_assets=(source.tar.gz source.tar.gz)
release_formats=(tarball tarball)
variants=(selected no-update first-current second-current absent-current absent-due first17 first22 second17 second22)

runtime_hooks_variant() {
  case "$variant" in first17 | second17) fault=checker17 ;; first22 | second22) fault=checker22 ;; esac
}
runtime_hooks_model() {
  release_outcomes_model
  setup_uv() { printf 'setup-uv\n' >> "$c/events"; }
  uv() {
    printf 'uv %s %s\n' "$PWD" "$*" >> "$c/events"
    cat "$PWD/source-tag" >> "$c/build-consumers"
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
  for log in build-consumers start-consumers; do : > "$c/$log"; done
  for index in "${!release_components[@]}"; do
    component=${release_components[index]}
    printf 'installed %s\n' "$component" > "$c/opt/$component/source-tag"
    printf '%s %s\n' "$component" "${release_tags[index]}" > "$c/payloads/$component/source-tag"
    printf 'controlled dependencies\n' > "$c/payloads/$component/requirements.txt"
  done
  mkdir -p "$c/opt/kometa/config" "$c/payloads/kometa/config"
  printf 'operator configuration\n' > "$c/opt/kometa/config/config.yml"
  printf 'incoming defaults\n' > "$c/payloads/kometa/config/config.yml"
  case "$variant" in
    first-current | absent-current | second17 | second22) printf '2.0.0\n' > "$c/home/.kometa" ;;
    second-current) printf '3.0.0\n' > "$c/home/.kometa-quickstart" ;;
  esac
  case "$variant" in absent-*) rm -rf -- "$c/opt/kometa-quickstart" ;; esac
  case "$variant" in second17 | second22) printf 'kometa-quickstart\n' > "$c/fault-component" ;; esac
  for component in "${release_components[@]}"; do command cp "$c/home/.$component" "$c/$component-marker-before"; done
}

kometa_component_assert() {
  local index=$1 published=$2 component tag
  component=${release_components[index]} tag=${release_tags[index]}
  if [[ "$published" == yes ]]; then
    check "$(cat "$c/opt/$component/source-tag")" "$component $tag" "$app/$mode/$variant $component selected source bytes"
    check "$(cat "$c/home/.$component")" "${tag#v}" "$app/$mode/$variant $component selected marker"
    check "$(grep -cxF "$component $tag" "$c/start-consumers" || true)" 1 "$app/$mode/$variant $component service reads its own raw release"
    check "$(grep -cxF "https://github.com/${release_repos[index]}/archive/refs/tags/$tag.tar.gz" "$c/downloads" || true)" 1 "$app/$mode/$variant $component exact archive requested"
  else
    check "$(cat "$c/opt/$component/source-tag")" "installed $component" "$app/$mode/$variant $component runtime unchanged"
    check "$(cmp -s "$c/home/.$component" "$c/$component-marker-before" && printf same || printf changed)" same "$app/$mode/$variant $component marker unchanged"
  fi
}

runtime_hooks_assert() {
  local first=no second=no second_requests=1
  case "$variant" in selected | second-current | absent-due) first=yes ;; esac
  case "$variant" in selected | first-current) second=yes ;; esac
  case "$variant" in first17 | first22 | absent-*) second_requests=0 ;; second17 | second22) second_requests=3 ;; esac
  kometa_component_assert 0 "$first"
  if [[ "$variant" != absent-* ]]; then kometa_component_assert 1 "$second"; fi
  check "$(grep -cF 'Kometa-Team/Quickstart/releases/latest' "$c/requests" || true)" "$second_requests" "$app/$mode/$variant directory/first-status gates next checker"
  check "$(cat "$c/opt/kometa/config/config.yml")" 'operator configuration' "$app/$mode/$variant keeps configuration"
  check "$(grep -c 'v9.0.0' "$c/downloads" || true)" 0 "$app/$mode/$variant no moving-latest deployment"
  case "$variant" in
    first17 | first22 | second17 | second22 | no-update | absent-current)
      check "$(stat -c %s "$c/downloads")" 0 "$app/$mode/$variant no deployment"
      check "$(stat -c %s "$c/services")" 0 "$app/$mode/$variant no service effects"
      check "$(stat -c %s "$c/build-consumers")" 0 "$app/$mode/$variant no compiler effects"
      ;;
  esac
  if [[ "$variant" == selected ]]; then
    check "$(awk '/^request kometa-quickstart$/ {print seen ? "ordered" : "early"; exit} /^service start kometa$/ {seen=1}' "$c/events")" ordered "$app/$mode/$variant first deployment completes before independent second check"
  fi
  if [[ "$expected" != 0 ]]; then check "$(cat "$c/state/$pending_key")" normal "$app/$mode/$variant error retains pending"; fi
  sha256sum "$c/local/sbin/update" > "$c/updater-before-retry"
}
runtime_hooks_retry_assert() {
  # Pending forces both components, including a component whose marker was current
  # before the failed second lookup. This is a fresh process of the same bundle.
  kometa_component_assert 0 yes
  kometa_component_assert 1 yes
  check "$(cat "$c/opt/kometa/config/config.yml")" 'operator configuration' "$app/$mode/$variant retry retains config"
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/updater-before-retry")" "$app/$mode/$variant retry frozen updater unchanged"
  check "$(cat "$c/attempt-latest")" "$(printf 'kometa\nkometa-quickstart')" "$app/$mode/$variant retry independently selects each component once"
  check "$(grep -c 'redoing it' "$c/retry-output" || true)" 1 "$app/$mode/$variant retry admits retained pending"
}
runtime_hooks_main "$@"
