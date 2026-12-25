#!/usr/bin/env bash
# Directory and service predicates surround independent app/timer components.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/release-outcomes.sh"
app=slskd
release_components=(slskd soularr)
release_repos=(slskd/slskd mrusse/soularr)
release_providers=(gh gh)
release_tags=(v2.0.0 v3.0.0)
release_arch=$(dpkg --print-architecture)
[[ "$release_arch" != amd64 ]] || release_arch=x64
release_assets=("slskd-2.0.0-linux-$release_arch.zip" source.tar.gz)
release_formats=(zip tarball)
variants=(selected no-update first-current second-current absent-current absent-due timer-inactive first17 first22 second17 second22)

runtime_hooks_variant() {
  case "$variant" in first17 | second17) fault=checker17 ;; first22 | second22) fault=checker22 ;; esac
}
runtime_hooks_model() {
  release_outcomes_model
  setup_uv() { printf 'setup-uv\n' >> "$c/events"; }
  uv() {
    printf 'uv %s\n' "$*" >> "$c/events"
    if [[ "$1" == venv ]]; then
      mkdir -p venv/bin
      printf 'deactivate() { :; }\n' > venv/bin/activate
    fi
    cat /opt/soularr/source-tag >> "$c/build-consumers"
  }
  systemctl() {
    printf '%s\n' "$*" >> "$c/services"
    printf 'service %s\n' "$*" >> "$c/events"
    case "$1" in
      is-active) [[ ! -f "$c/timer-inactive" ]] ;;
      start)
        [[ "${!#}" != slskd ]] || cat /opt/slskd/source-tag >> "$c/start-consumers"
        ;;
      restart) cat /opt/soularr/source-tag >> "$c/start-consumers" ;;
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
  done
  mkdir -p "$c/opt/slskd/config" "$c/payloads/slskd/config"
  printf 'operator: retained\n' > "$c/opt/slskd/config/slskd.yml"
  printf 'incoming: default\n' > "$c/payloads/slskd/config/slskd.yml"
  printf 'operator config\n' > "$c/opt/soularr/config.ini"
  printf 'operator runner\n' > "$c/opt/soularr/run.sh"
  printf 'incoming config\n' > "$c/payloads/soularr/config.ini"
  printf 'incoming runner\n' > "$c/payloads/soularr/run.sh"
  printf 'controlled dependencies\n' > "$c/payloads/soularr/requirements.txt"
  case "$variant" in
    first-current | absent-current | second17 | second22) printf '2.0.0\n' > "$c/home/.slskd" ;;
    second-current) printf '3.0.0\n' > "$c/home/.soularr" ;;
  esac
  case "$variant" in
    absent-*) rm -rf -- "$c/opt/soularr" ;;
    *) printf '[Service]\n' > "$c/etc/systemd/system/soularr.service" ;;
  esac
  [[ "$variant" != timer-inactive ]] || : > "$c/timer-inactive"
  case "$variant" in second17 | second22) printf 'soularr\n' > "$c/fault-component" ;; esac
  for component in "${release_components[@]}"; do command cp "$c/home/.$component" "$c/$component-marker-before"; done
}
slskd_component_assert() {
  local index=$1 published=$2 component tag
  component=${release_components[index]} tag=${release_tags[index]}
  if [[ "$published" == yes ]]; then
    check "$(cat "$c/opt/$component/source-tag")" "$component $tag" "$app/$mode/$variant $component selected source"
    check "$(cat "$c/home/.$component")" "${tag#v}" "$app/$mode/$variant $component selected marker"
    check "$(grep -cxF "$component $tag" "$c/start-consumers" || true)" 1 "$app/$mode/$variant service/timer consumes its component"
  else
    check "$(cat "$c/opt/$component/source-tag")" "installed $component" "$app/$mode/$variant $component runtime unchanged"
    check "$(cmp -s "$c/home/.$component" "$c/$component-marker-before" && printf same || printf changed)" same "$app/$mode/$variant $component marker unchanged"
  fi
}
slskd_state_assert() {
  check "$(cat "$c/opt/slskd/config/slskd.yml")" 'operator: retained' "$app/$mode/$variant retains main config"
  if [[ "$variant" != absent-* ]]; then
    check "$(cat "$c/opt/soularr/config.ini")" 'operator config' "$app/$mode/$variant retains independent config"
    check "$(cat "$c/opt/soularr/run.sh")" 'operator runner' "$app/$mode/$variant retains timer runner"
  fi
}
runtime_hooks_assert() {
  local first=no second=no second_requests=1
  case "$variant" in selected | second-current | absent-due | timer-inactive) first=yes ;; esac
  case "$variant" in selected | first-current | timer-inactive) second=yes ;; esac
  case "$variant" in first17 | first22 | absent-*) second_requests=0 ;; second17 | second22) second_requests=3 ;; esac
  slskd_component_assert 0 "$first"
  if [[ "$variant" != absent-* ]]; then slskd_component_assert 1 "$second"; fi
  slskd_state_assert
  check "$(grep -cF 'mrusse/soularr/releases/latest' "$c/requests" || true)" "$second_requests" "$app/$mode/$variant ordered directory/first-status gating"
  check "$(grep -c 'v9.0.0' "$c/downloads" || true)" 0 "$app/$mode/$variant moving latest never deployed"
  case "$variant" in
    no-update | absent-current | first17 | first22 | second17 | second22)
      check "$(stat -c %s "$c/downloads")" 0 "$app/$mode/$variant no deployment"
      check "$(stat -c %s "$c/services")" 0 "$app/$mode/$variant no service/timer effects"
      check "$(stat -c %s "$c/build-consumers")" 0 "$app/$mode/$variant no later compiler effects"
      ;;
    selected | first-current | timer-inactive)
      check "$(grep -c '^is-active soularr.timer$' "$c/services" || true)" 1 "$app/$mode/$variant due dependency checks timer activity"
      local stops=2
      [[ "$variant" != first-current && "$variant" != timer-inactive ]] || stops=1
      check "$(grep -c '^stop soularr.timer soularr.service$' "$c/services" || true)" "$stops" "$app/$mode/$variant service predicate preserves stop count"
      ;;
  esac
  sha256sum "$c/local/sbin/update" > "$c/updater-before-retry"
}
runtime_hooks_retry_assert() {
  slskd_component_assert 0 yes
  slskd_component_assert 1 yes
  slskd_state_assert
  check "$(cat "$c/attempt-latest")" "$(printf 'slskd\nsoularr')" "$app/$mode/$variant retry selects components independently"
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/updater-before-retry")" "$app/$mode/$variant retry uses frozen updater"
  check "$(grep -c 'redoing it' "$c/retry-output" || true)" 1 "$app/$mode/$variant fresh pending retry"
}
runtime_hooks_main "$@"
