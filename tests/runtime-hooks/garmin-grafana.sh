#!/usr/bin/env bash
# A migrated region reaches the service whether the release check finds no update or fails.
# Native uv environment parsing remains in maintenance-garmin-env.py's owner.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/release-outcomes.sh"
app=garmin-grafana
release_components=(garmin-grafana)
release_repos=(arpanghosh8453/garmin-grafana)
release_providers=(gh)
release_tags=(v2.0.0)
release_assets=(source.tar.gz)
release_formats=(tarball)
variants=(selected no-update region-selected region-current checker17 checker22 region17 region22)

runtime_hooks_variant() {
  case "$variant" in checker17 | region17) fault=checker17 ;; checker22 | region22) fault=checker22 ;; esac
}
runtime_hooks_model() {
  release_outcomes_model
  uv() {
    printf '%s|%s|%s\n' "$*" "$(cat /opt/garmin-grafana/source-tag)" "${GARMINCONNECT_IS_CN-unset}" >> "$c/build-consumers"
  }
  systemctl() {
    printf '%s\n' "$*" >> "$c/services"
    if [[ "$*" == 'start garmin-grafana' || "$*" == 'restart garmin-grafana' ]]; then
      # Read only the controlled fixture config after the actual hook's edits.
      (
        source /opt/garmin-grafana/.env
        printf '%s|%s\n' "$(cat /opt/garmin-grafana/source-tag)" "$GARMINCONNECT_IS_CN"
      ) >> "$c/start-consumers"
    fi
    return 0
  }
}
runtime_hooks_setup() {
  release_outcomes_setup
  mkdir -p "$c/opt/garmin-grafana/.garminconnect" "$c/payloads/garmin-grafana/Grafana_Dashboard" "$c/payloads/garmin-grafana/Grafana_Datasource"
  mkdir -p "$c/etc/grafana/provisioning/datasources" "$c/etc/grafana/provisioning/dashboards"
  printf 'installed garmin-grafana\n' > "$c/opt/garmin-grafana/source-tag"
  printf 'garmin-grafana v2.0.0\n' > "$c/payloads/garmin-grafana/source-tag"
  printf '${DS_GARMIN_STATS}\n' > "$c/payloads/garmin-grafana/Grafana_Dashboard/Garmin-Grafana-Dashboard.json"
  printf 'influxdb:8086 influxdb_user influxdb_secret_password GarminStats\n' > "$c/payloads/garmin-grafana/Grafana_Datasource/influxdb.yaml"
  printf 'operator token\n' > "$c/opt/garmin-grafana/.garminconnect/token"
  printf 'INFLUXDB_USERNAME=fixture\nINFLUXDB_PASSWORD=fixture-password\nINFLUXDB_DATABASE=fixture-db\n' > "$c/opt/garmin-grafana/.env"
  case "$variant" in
    region-*) printf 'GARMIN_IS_CN=True\n' >> "$c/opt/garmin-grafana/.env" ;;
    region17 | region22) printf 'GARMIN_IS_CN=True\n' >> "$c/opt/garmin-grafana/.env" ;;
    *) printf 'GARMINCONNECT_IS_CN=False\n' >> "$c/opt/garmin-grafana/.env" ;;
  esac
  command cp "$c/opt/garmin-grafana/.env" "$c/config-expected"
  case "$variant" in region*) printf '\nGARMINCONNECT_IS_CN=True\n' >> "$c/config-expected" ;; esac
  [[ "$variant" != region-current ]] || printf '2.0.0\n' > "$c/home/.garmin-grafana"
  command cp "$c/home/.garmin-grafana" "$c/marker-before"
  for log in build-consumers start-consumers; do : > "$c/$log"; done
}
# The migrated setting is applied before the failed check is returned; its exact
# service effects are asserted below. Every other failure starts nothing.
eval "$(declare -f runtime_hooks_failure_services_assert | sed '1s/runtime_hooks_failure_services_assert/garmin_base_failure_services_assert/')"
runtime_hooks_failure_services_assert() {
  case "$variant" in region17 | region22) ;; *) garmin_base_failure_services_assert ;; esac
}
garmin_state_assert() {
  check "$(cmp -s "$c/config-expected" "$c/opt/garmin-grafana/.env" && printf same || printf changed)" same "$app/$mode/$variant only existing pre-check region migration changes config"
  check "$(cat "$c/opt/garmin-grafana/.garminconnect/token")" 'operator token' "$app/$mode/$variant retains token"
}
garmin_selected_assert() {
  local region=False applied=''
  [[ "$variant" != region* ]] || region=True
  [[ "$variant" != region-selected ]] || applied=$'installed garmin-grafana|True\n'
  check "$(cat "$c/opt/garmin-grafana/source-tag")" 'garmin-grafana v2.0.0' "$app/$mode/$variant selected source"
  check "$(cat "$c/home/.garmin-grafana")" 2.0.0 "$app/$mode/$variant selected marker"
  check "$(cat "$c/build-consumers")" "sync --locked --project /opt/garmin-grafana/|garmin-grafana v2.0.0|$region" "$app/$mode/$variant actual dependency boundary receives selected source and region"
  check "$(cat "$c/start-consumers")" "${applied}garmin-grafana v2.0.0|$region" "$app/$mode/$variant service consumer sees selected version and region"
  check "$(cat "$c/downloads")" 'https://github.com/arpanghosh8453/garmin-grafana/archive/refs/tags/v2.0.0.tar.gz' "$app/$mode/$variant raw selected archive despite moving latest"
}
runtime_hooks_assert() {
  garmin_state_assert
  if [[ "$variant" == selected || "$variant" == region-selected ]]; then
    garmin_selected_assert
    local services=$'stop garmin-grafana\nstart garmin-grafana\nrestart grafana-server'
    [[ "$variant" == selected ]] || services=$'restart garmin-grafana\n'"$services"
    check "$(cat "$c/services")" "$services" "$app/$mode/$variant retained due lifecycle"
  else
    check "$(cat "$c/opt/garmin-grafana/source-tag")" 'installed garmin-grafana' "$app/$mode/$variant prior runtime retained"
    check "$(cmp -s "$c/marker-before" "$c/home/.garmin-grafana" && printf same || printf changed)" same "$app/$mode/$variant marker unchanged"
    check "$(stat -c %s "$c/downloads")" 0 "$app/$mode/$variant no deployment"
    check "$(stat -c %s "$c/build-consumers")" 0 "$app/$mode/$variant no dependency build"
    if [[ "$variant" == region* ]]; then
      check "$(cat "$c/services")" 'restart garmin-grafana' "$app/$mode/$variant migrated region applied once, also when the lookup fails"
      check "$(cat "$c/start-consumers")" 'installed garmin-grafana|True' "$app/$mode/$variant repaired region reaches installed service"
      : > "$c/start-consumers" # a retry records its own start
    else
      check "$(stat -c %s "$c/services")" 0 "$app/$mode/$variant no restart with unchanged config"
    fi
  fi
  sha256sum "$c/local/sbin/update" > "$c/updater-before-retry"
}
runtime_hooks_retry_assert() {
  garmin_state_assert
  garmin_selected_assert
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/updater-before-retry")" "$app/$mode/$variant fresh retry uses frozen updater"
  check "$(grep -c 'redoing it' "$c/retry-output" || true)" 1 "$app/$mode/$variant retry admits pending"
}
runtime_hooks_main "$@"
