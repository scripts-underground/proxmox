#!/usr/bin/env bash
# Two same-release payloads and independent Logs assets reach real publication.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/release-outcomes.sh"
app=victoriametrics
release_components=(victoriametrics vmutils victorialogs vlutils)
release_repos=(VictoriaMetrics/VictoriaMetrics VictoriaMetrics/VictoriaMetrics VictoriaMetrics/VictoriaLogs VictoriaMetrics/VictoriaLogs)
release_providers=(gh gh gh gh)
release_tags=(v2.0.0 v2.0.0 v4.0.0 v4.0.0)
release_assets=()
release_formats=(prebuild prebuild prebuild prebuild)
variants=(selected pinned no-update checker17 checker22 checker-one malformed)

victoriametrics_assets() {
  local arch=$1
  release_assets=("victoria-metrics-linux-$arch-${release_tags[0]}.tar.gz" "vmutils-linux-$arch-${release_tags[1]}.tar.gz"
    "victoria-logs-linux-$arch-${release_tags[2]}.tar.gz" "vlutils-linux-$arch-${release_tags[3]}.tar.gz")
}
victoriametrics_curl() {
  local out='' format='' url='' repo component tag first second body status=0 arch
  while (($#)); do
    case "$1" in
      -o)
        out=$2
        shift
        ;;
      -w)
        format=$2
        shift
        ;;
      https:*) url=$1 ;;
    esac
    shift
  done
  case "$url" in
    https://fixture.invalid/*)
      release_outcomes_download "$out" "$url"
      return
      ;;
    https://api.github.com/repos/VictoriaMetrics/VictoriaMetrics/releases*)
      repo=VictoriaMetrics component=victoriametrics tag=${release_tags[0]}
      first=victoria-metrics second=vmutils
      ;;
    https://api.github.com/repos/VictoriaMetrics/VictoriaLogs/releases*)
      repo=VictoriaLogs component=victorialogs tag=${release_tags[2]}
      first=victoria-logs second=vlutils
      ;;
    *)
      printf 'Unexpected Victoria metadata URL: %s\n' "$url" >&2
      return 65
      ;;
  esac
  printf '%s\n' "$url" >> "$c/requests"
  printf 'request %s\n' "$component" >> "$c/events"
  case "$url" in
    "https://api.github.com/repos/VictoriaMetrics/$repo/releases/latest" | "https://api.github.com/repos/VictoriaMetrics/$repo/releases")
      printf '%s\n' "$component" >> "$c/attempt-latest"
      # Logs is deliberately independent and stable across its existing requests.
      if [[ "$component" == victoriametrics && $(grep -cxF "$component" "$c/attempt-latest") != 1 ]]; then tag=v9.0.0; fi
      ;;
    "https://api.github.com/repos/VictoriaMetrics/$repo/releases/tags/"*) tag=${url##*/} ;;
    *) return 65 ;;
  esac
  arch=$(cat "$c/architecture")
  first="$first-linux-$arch-$tag.tar.gz" second="$second-linux-$arch-$tag.tar.gz"
  body=$(command jq -cn --arg tag "$tag" --arg first "$first" --arg second "$second" \
    --arg a "https://fixture.invalid/$component/$tag/$first" \
    --arg b "https://fixture.invalid/$([[ "$component" == victoriametrics ]] && printf vmutils || printf vlutils)/$tag/$second" \
    '{tag_name:$tag,draft:false,prerelease:false,assets:[{name:$first,browser_download_url:$a},{name:$second,browser_download_url:$b}]}') || return $?
  if [[ "$url" == "https://api.github.com/repos/VictoriaMetrics/$repo/releases" ]]; then body="[$body]"; fi
  if [[ "$component" == victoriametrics ]]; then
    case "$APP_FAULT" in
      checker17) status=17 ;;
      checker22) status=22 ;;
      checker-one) status=1 ;;
      malformed) body='{"tag_name":null}' ;;
    esac
  fi
  if [[ -n "$out" ]]; then printf '%s\n' "$body" > "$out"; else printf '%s\n' "$body"; fi
  [[ -z "$format" ]] || printf 200
  return "$status"
}
runtime_hooks_model() {
  release_outcomes_model
  release_tags[0]=$(cat "$c/app-tag") release_tags[1]=$(cat "$c/app-tag")
  var_appversion=$(cat "$c/app-pin")
  victoriametrics_assets "$(cat "$c/architecture")"
  local log
  for log in requests downloads events services start-consumers; do : > "$c/$log"; done
  curl() { victoriametrics_curl "$@"; }
  systemctl() {
    printf '%s\n' "$*" >> "$c/services"
    printf 'service %s\n' "$*" >> "$c/events"
    case "$*" in
      'stop victoriametrics' | 'stop victoriametrics-logs' | 'stop vmagent' | 'stop vmalert') ;;
      'start victoriametrics') /opt/victoriametrics/victoria-metrics-prod >> "$c/start-consumers" ;;
      'start victoriametrics-logs') /opt/victoriametrics/victoria-logs-prod >> "$c/start-consumers" ;;
      'start vmagent') /opt/victoriametrics/vmagent-prod >> "$c/start-consumers" ;;
      'start vmalert') /opt/victoriametrics/vmalert-prod >> "$c/start-consumers" ;;
      *) return 65 ;;
    esac
  }
}
runtime_hooks_setup() {
  release_tags=(v2.0.0 v2.0.0 v4.0.0 v4.0.0)
  [[ "$variant" != pinned ]] || release_tags=(v1.8.0 v1.8.0 v4.0.0 v4.0.0)
  release_outcomes_setup
  dpkg --print-architecture > "$c/architecture"
  victoriametrics_assets "$(cat "$c/architecture")"
  printf '%s\n' "${release_tags[0]}" > "$c/app-tag"
  : > "$c/app-pin"
  [[ "$variant" != pinned ]] || printf '%s\n' "${release_tags[0]}" > "$c/app-pin"
  mkdir -p "$c/opt/victoriametrics/data"
  printf 'operator metrics\n' > "$c/opt/victoriametrics/data/retained"
  local index component executable service
  local -a executables=(victoria-metrics-prod vmagent-prod victoria-logs-prod vlutils-prod)
  for index in "${!release_components[@]}"; do
    component=${release_components[index]} executable=${executables[index]}
    release_outcomes_write_executable "$c/opt/victoriametrics/$executable" "installed $component"
    release_outcomes_write_executable "$c/payloads/$component/$executable" "$component ${release_tags[index]}"
    command cp "$c/home/.$component" "$c/$component-marker-before"
  done
  release_outcomes_write_executable "$c/opt/victoriametrics/vmalert-prod" 'installed vmalert'
  release_outcomes_write_executable "$c/payloads/vmutils/vmalert-prod" "vmalert ${release_tags[1]}"
  for service in victoriametrics victoriametrics-logs vmagent vmalert; do
    printf '[Service]\n# operator %s\n' "$service" > "$c/etc/systemd/system/$service.service"
  done
}
victoriametrics_state_assert() {
  runtime_hooks_configuration_assert
  check "$(cat "$c/opt/victoriametrics/data/retained")" 'operator metrics' "$app/$mode/$variant metrics data retained"
  local service
  for service in victoriametrics victoriametrics-logs vmagent vmalert; do
    check "$(cat "$c/etc/systemd/system/$service.service")" "$(printf '[Service]\n# operator %s' "$service")" "$app/$mode/$variant $service unit retained"
  done
}
victoriametrics_selected_assert() {
  victoriametrics_state_assert
  local index component executable
  local -a executables=(victoria-metrics-prod vmagent-prod victoria-logs-prod vlutils-prod)
  for index in "${!release_components[@]}"; do
    component=${release_components[index]} executable=${executables[index]}
    check "$("$c/opt/victoriametrics/$executable")" "$component ${release_tags[index]}" "$app/$mode/$variant published $component consumer"
    check "$(cat "$c/home/.$component")" "${release_tags[index]#v}" "$app/$mode/$variant $component marker"
    check "$(grep -cxF "https://fixture.invalid/$component/${release_tags[index]}/${release_assets[index]}" "$c/downloads" || true)" 1 "$app/$mode/$variant exact $component tag and asset"
  done
  check "$(cat "$c/start-consumers")" "$(printf 'victoriametrics %s\nvictorialogs v4.0.0\nvmutils %s\nvmalert %s' "${release_tags[0]}" "${release_tags[1]}" "${release_tags[1]}")" "$app/$mode/$variant services consume both Metrics payloads and independent Logs"
  check "$(cat "$c/services")" "$(printf 'stop victoriametrics\nstop victoriametrics-logs\nstop vmagent\nstop vmalert\nstart victoriametrics\nstart victoriametrics-logs\nstart vmagent\nstart vmalert')" "$app/$mode/$variant stop/publish/start sequence"
  check "$(wc -l < "$c/downloads")" 4 "$app/$mode/$variant each component published once"
  check "$(grep -cxF victoriametrics "$c/attempt-latest" || true)" "$([[ -s "$c/app-pin" ]] && printf 0 || printf 1)" "$app/$mode/$variant main pin or single latest selection"
  check "$(grep -cxF victorialogs "$c/attempt-latest" || true)" 4 "$app/$mode/$variant independent Logs metadata and deployments"
  check "$(grep -cxF "https://api.github.com/repos/VictoriaMetrics/VictoriaMetrics/releases/tags/${release_tags[0]}" "$c/requests" || true)" "$([[ -s "$c/app-pin" ]] && printf 3 || printf 2)" "$app/$mode/$variant both publishers consume checked raw Metrics tag"
  check "$(grep -c v9.0.0 "$c/downloads" || true)" 0 "$app/$mode/$variant moving Metrics latest never published"
}
runtime_hooks_assert() {
  victoriametrics_state_assert
  if [[ "$expected" == 0 && "$variant" != no-update ]]; then
    victoriametrics_selected_assert
  else
    local index component executable
    local -a executables=(victoria-metrics-prod vmagent-prod victoria-logs-prod vlutils-prod)
    for index in "${!release_components[@]}"; do
      component=${release_components[index]} executable=${executables[index]}
      check "$("$c/opt/victoriametrics/$executable")" "installed $component" "$app/$mode/$variant prior $component retained"
      check "$(cmp -s "$c/$component-marker-before" "$c/home/.$component" && printf same || printf changed)" same "$app/$mode/$variant $component marker retained"
    done
    check "$("$c/opt/victoriametrics/vmalert-prod")" 'installed vmalert' "$app/$mode/$variant prior alert consumer retained"
    check "$(stat -c %s "$c/services")" 0 "$app/$mode/$variant no service effects"
    check "$(stat -c %s "$c/downloads")" 0 "$app/$mode/$variant no deployment"
    check "$(grep -c VictoriaLogs "$c/requests" || true)" 0 "$app/$mode/$variant main no-op or error prevents Logs lookup"
    if [[ "$expected" != 0 ]]; then
      check "$(cat "$c/state/$pending_key")" normal "$app/$mode/$variant error retains pending"
      check "$(grep -cE 'No update available|Updated successfully!' "$c/output" || true)" 0 "$app/$mode/$variant error is not a no-op"
    fi
  fi
  sha256sum "$c/local/sbin/update" > "$c/updater-before-retry"
}
runtime_hooks_retry_assert() {
  victoriametrics_selected_assert
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/updater-before-retry")" "$app/$mode/$variant identical frozen retry command"
  check "$(grep -c 'redoing it' "$c/retry-output" || true)" 1 "$app/$mode/$variant fresh process consumes pending"
}
runtime_hooks_main "$@"
