#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/addon-release.sh"
app=actual-budget-prometheus-exporter
release_app=$app release_mode=tarball release_asset=unused.tar.gz
variants=(checker no-update selected custom-fresh custom-update custom-checker custom-uninstall custom-uninstall-stop)
runtime_hooks_variant() {
  case "$variant" in
    checker | custom-checker) fault=checker ;;
    custom-fresh) role=install ;;
    custom-uninstall) role=uninstall ;;
    custom-uninstall-stop) role=uninstall fault=stop ;;
  esac
}
runtime_hooks_model() {
  addon_release_model
  OS_FAMILY=debian OS_TYPE=debian INIT_SYSTEM=systemd
  apt() { :; }
  npm() {
    printf '%s:%s\n' "$*" "$PWD" >> "$c/npm-calls"
    # Observe the actual cwd/source; never create a missing deployment root.
    [[ -f code ]] && cmp -s code "$c/payload/code" || return 91
    case "$*" in
      ci) ;;
      'run build')
        mkdir -p dist
        printf 'built from %s\n' "$(cat code)" > dist/app.js
        ;;
      *) return 92 ;;
    esac
  }
  systemctl() {
    local action=$1 service=${!#}
    printf '%s\n' "$*" >> "$c/services"
    [[ "$service" == "$app" ]] || return 93
    case "$action" in
      show)
        # Preserve systemd's property output and successful query status.
        if [[ -f "$var_addon_service_path" ]]; then
          printf 'LoadState=loaded\nActiveState=%s\nUnitFileState=%s\n' "$(cat "$c/service-state")" "$(cat "$c/service-enabled")"
        else
          printf 'LoadState=not-found\nActiveState=inactive\nUnitFileState=\n'
        fi
        ;;
      stop | disable)
        if [[ "$APP_ROLE" == uninstall ]]; then
          # Required shutdown must see the complete, still-installed footprint.
          local path
          for path in "$var_addon_install_path/code" "$var_addon_install_path/dist/app.js" "$var_addon_config_path" "$var_addon_service_path" "$c/local/sbin/update" "$c/local/sbin/uninstall" "$c/aliases/update" "$c/aliases/uninstall" "$c/addons/$app"; do
            [[ -f "$path" ]] || return 94
          done
          printf '%s\n' "$action" >> "$c/shutdown-before-removal"
        fi
        if [[ "$action" == stop ]]; then
          [[ "$APP_FAULT" != stop ]] || return 48
          printf 'inactive\n' > "$c/service-state"
        else
          [[ "$(cat "$c/service-state")" == inactive ]] || return 95
          printf 'disabled\n' > "$c/service-enabled"
        fi
        ;;
      start | enable)
        [[ -f "$var_addon_install_path/dist/app.js" ]] || return 96
        printf 'active\n' > "$c/service-state"
        ;;
      *) return 97 ;;
    esac
    return 0
  }
}
addon_release_setup() {
  code_path="/opt/$app"
  config_path="/opt/$app.env"
  service_path="$c/etc/systemd/system/$app.service"
  # Context is read before source declarations, then baked by the real producer.
  # The script's default unit path is the real /etc of the machine running this.
  printf 'var_addon_service_path=%q\n' "$service_path" > "$c/context.sh"
  : > "$c/npm-calls"
  : > "$c/shutdown-before-removal"
  printf 'enabled\n' > "$c/service-enabled"
  if [[ "$variant" == custom-* ]]; then
    code_path=/opt/exporter-custom-code
    printf 'var_addon_install_path=%q\n' "$code_path" >> "$c/context.sh"
    mkdir -p "$c/opt/$app"
    printf 'unrelated default-path sentinel\nkeep these bytes\n' > "$c/default-before"
    cp "$c/default-before" "$c/opt/$app/code"
  fi
  if [[ "$role" == install ]]; then
    printf 'inactive\n' > "$c/service-state"
    printf 'http://actual.invalid:5006\nfixture-password\nfixture-budget\n\n3001\n' > "$c/stdin"
  else
    mkdir -p "$c$code_path/dist"
    printf 'old code\n' > "$c$code_path/code"
    printf 'built from old code\n' > "$c$code_path/dist/app.js"
    printf 'ACTUAL_SERVER_URL="http://operator.invalid:5006"\nPORT="3001"\n' > "$c$config_path"
    cat > "$service_path" << EOF
[Service]
WorkingDirectory=$code_path
EnvironmentFile=$config_path
ExecStart=/usr/bin/node $code_path/dist/app.js
# operator unit settings
EOF
    cp "$c$config_path" "$c/config-before"
    cp "$service_path" "$c/unit-before"
    printf 'active\n' > "$c/service-state"
    if [[ "$variant" == custom-update || "$variant" == custom-checker ]]; then
      printf 'normal\n' > "$c/state/$pending_key"
    fi
  fi
}
exporter_default_assert() {
  [[ "$variant" == custom-* ]] || return 0
  check "$(cmp -s "$c/default-before" "$c/opt/$app/code" && printf same || printf changed)" same "$app/$variant unrelated default sentinel byte-identical"
}
exporter_config_assert() {
  check "$(cmp -s "$c/config-before" "$c$config_path" && printf same || printf changed)" same "$app/$variant existing configuration byte-identical"
  check "$(cmp -s "$c/unit-before" "$service_path" && printf same || printf changed)" same "$app/$variant existing service unit byte-identical"
}
addon_release_consumer_assert() {
  check "$(cat "$c$code_path/code")" 'new code' "$app/$variant selected source consumer"
  check "$(cat "$c$code_path/dist/app.js")" 'built from new code' "$app/$variant build artifact uses selected source"
  check "$(cat "$c/npm-calls")" "$(printf 'ci:%s\nrun build:%s' "$code_path" "$code_path")" "$app/$variant npm consumes configured cwd"
  check "$(cat "$c/home/.$app")" 2.0.0 "$app/$variant selected release marker"
  check "$(cat "$c/service-state")" active "$app/$variant service starts after build"
  check "$(grep '^WorkingDirectory=' "$service_path")" "WorkingDirectory=$code_path" "$app/$variant unit uses configured code directory"
  check "$(grep '^ExecStart=' "$service_path")" "ExecStart=/usr/bin/node $code_path/dist/app.js" "$app/$variant unit consumes configured build artifact"
  check "$(grep '^EnvironmentFile=' "$service_path")" "EnvironmentFile=$config_path" "$app/$variant unit retains existing config path"
}
runtime_hooks_expected() {
  case "$fault" in checker) expected=17 ;; stop) expected=48 ;; esac
}
runtime_hooks_assert() {
  exporter_default_assert
  if [[ "$role" == uninstall ]]; then
    local path outcome=absent shutdown=$'stop\ndisable'
    if [[ "$fault" == stop ]]; then outcome=present shutdown=stop; fi
    for path in "$c$code_path" "$c$config_path" "$service_path" "$c/home/.$app"; do
      check "$(test -e "$path" && printf present || printf absent)" "$outcome" "$app/$variant scoped uninstall owns $path"
    done
    check "$(cat "$c/shutdown-before-removal")" "$shutdown" "$app/$variant required shutdown precedes removal"
    check "$(grep -Ec '^show ' "$c/services" || true)" 1 "$app/$variant queries native service properties"
    check "$(grep -E '^(stop|disable) ' "$c/services" || true)" "$(printf '%s' "$shutdown" | sed "s/$/ -- $app/")" "$app/$variant intended service shutdown sequence"
    check "$(stat -c %s "$c/downloads")" 0 "$app/$variant uninstall never deploys"
    check "$(stat -c %s "$c/npm-calls")" 0 "$app/$variant uninstall never builds"
    if [[ "$fault" == stop ]]; then
      exporter_config_assert
      check "$(cat "$c$code_path/code")" 'old code' "$app/$variant stop failure retains prior source"
      check "$(cat "$c$code_path/dist/app.js")" 'built from old code' "$app/$variant stop failure retains prior build"
      check "$(cat "$c/service-state")" active "$app/$variant failed stop leaves service active"
      check "$(cat "$c/service-enabled")" enabled "$app/$variant failed stop never disables"
      check "$(grep -c 'has been uninstalled' "$c/output" || true)" 0 "$app/$variant no false uninstall success"
    else
      check "$(cat "$c/service-state")" inactive "$app/$variant uninstall stops service"
      check "$(cat "$c/service-enabled")" disabled "$app/$variant uninstall disables service"
    fi
    return
  fi
  if [[ "$role" == install || "$variant" == selected || "$variant" == custom-update ]]; then
    addon_release_consumer_assert
    local tag_requests=1
    [[ "$role" != install ]] || tag_requests=0
    check "$(grep -c '/releases/tags/v2.0.0$' "$c/requests" || true)" "$tag_requests" "$app/$variant binds selected raw tag"
    check "$(grep -c '/releases/latest$' "$c/requests" || true)" 1 "$app/$variant does not resolve latest twice"
    check "$(grep -c 'v9.0.0' "$c/downloads" || true)" 0 "$app/$variant never deploys moved latest"
    check "$(cat "$c/downloads")" 'https://github.com/sakowicz/actual-budget-prometheus-exporter/archive/refs/tags/v2.0.0.tar.gz' "$app/$variant selected archive reaches publisher"
    if [[ "$role" == install ]]; then
      check "$(cat "$c/services")" "enable -q --now $app" "$app/$variant fresh install enables intended service"
      check "$(grep '^ACTUAL_SERVER_URL=' "$c$config_path")" 'ACTUAL_SERVER_URL="http://actual.invalid:5006"' "$app/$variant writes supplied configuration"
      check "$(test -f "$c/addons/$pending_key" && printf present || printf absent)" present "$app/$variant install owner publishes marker"
    else
      check "$(cat "$c/services")" "$(printf 'stop %s\nstart %s' "$app" "$app")" "$app/$variant update restarts intended service"
    fi
  else
    check "$(stat -c %s "$c/downloads")" 0 "$app/$variant no deployment"
    check "$(stat -c %s "$c/npm-calls")" 0 "$app/$variant no build effects"
    check "$(stat -c %s "$c/services")" 0 "$app/$variant no service effects"
    check "$(cat "$c$code_path/code")" 'old code' "$app/$variant prior source retained"
    check "$(cat "$c$code_path/dist/app.js")" 'built from old code' "$app/$variant prior build retained"
    if [[ "$fault" == checker ]]; then
      check "$(cat "$c/home/.$app")" 1.0.0 "$app/$variant checker failure retains release marker"
      check "$(cat "$c/state/$pending_key")" normal "$app/$variant checker failure retains pending outcome"
    fi
  fi
  [[ "$role" != update ]] || exporter_config_assert
}
runtime_hooks_retry_assert() {
  addon_release_consumer_assert
  exporter_config_assert
  exporter_default_assert
  check "$(cat "$c/services")" "$(printf 'stop %s\nstart %s' "$app" "$app")" "$app/$variant cold retry restarts intended service"
}
runtime_hooks_main "$@"
