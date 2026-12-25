#!/usr/bin/env bash
# Controlled web/config consumer and real release archives; native proof is separate.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/release-executable.sh"
app=scrutiny
release_display=Scrutiny
release_component=scrutiny-web
release_repo=AnalogJ/scrutiny
release_service=scrutiny
release_format=raw
release_root=/opt/scrutiny
release_consumer=scrutiny-web
release_resolves_identity=1
release_config_path=config/scrutiny.yaml
release_persistent_paths=(config/scrutiny.db config/scrutiny.db-wal config/scrutiny.db-shm data/metrics 'custom state/token')
release_executable_asset() { printf 'scrutiny-web-linux-%s\n' "$1"; }
release_executable_member() { printf 'scrutiny-web-linux-%s\n' "$1"; }

# Install and update publish the same executable/frontend pair. Update variants may
# name the installed layout in a fourth field; the default is an operator's own unit
# and configuration.
runtime_hooks_variant() {
  IFS=: read -r release_arch role release_scenario scrutiny_layout <<< "$variant"
  case "$release_scenario" in
    pinned | selected | no-update | pending-same) fault=none ;;
    *) fault=$release_scenario ;;
  esac
  [[ "$role" == install || -n "$scrutiny_layout" ]] || scrutiny_layout=configured
}
for callback in runtime_hooks_setup runtime_hooks_expected runtime_hooks_failure_services_assert; do
  eval "$(declare -f "$callback" | sed "1s/$callback/scrutiny_base_$callback/")"
done

scrutiny_fixture_config_read() {
  python3 - "$@" << 'PY'
from pathlib import Path
import re
import sys


def consume_fresh_configuration(root, config):
    # Fixed fresh document observer, not Scrutiny's native layered YAML parser.
    expected = '''version: 1
web:
  listen:
    port: 80
    host: 0.0.0.0
  database:
    location: /opt/scrutiny/config/scrutiny.db
  src:
    frontend:
      path: /opt/scrutiny/web
  influxdb:
    scheme: http
    host: localhost
    port: 8086
    org: scrutiny
    bucket: metrics
    init_username: admin
'''
    text = config.read_text()
    assert text.startswith(expected), 'native-shaped fresh configuration'
    secrets = re.fullmatch(r'    init_password: "([0-9a-f]{64})"\n    token: "([0-9a-f]{128})"\n', text[len(expected):])
    assert secrets, 'independent fixed-length hex credentials'
    assert secrets[1] != secrets[2][:64], 'independent entropy inputs'
    assert config.stat().st_mode & 0o777 == int(sys.argv[3], 8), 'configuration mode'
    print('CONFIG sqlite=/opt/scrutiny/config/scrutiny.db frontend=/opt/scrutiny/web')
    print('INFLUX http://localhost:8086 org=scrutiny bucket=metrics user=admin')
    print((root / 'web/index.html').read_text().strip())
    print((root / 'web/app.js').read_text().strip())


if __name__ == '__main__':
    consume_fresh_configuration(Path(sys.argv[1]), Path(sys.argv[2]))
PY
}

scrutiny_model() {
  local callback
  scrutiny_runtime_copy_seen=0
  for callback in curl curl_download mv dpkg systemctl; do
    eval "$(declare -f "$callback" | sed "1s/$callback/scrutiny_base_$callback/")"
  done
  setup_deb822_repo() {
    printf 'repository\n' >> "$c/fresh-events"
    printf '%s\n' "$*" >> "$c/repositories"
    [[ "$APP_FAULT" != repository ]] || return 44
  }
  apt() {
    printf '%s\n' "$*" >> "$c/packages"
    [[ "$*" == 'install -y influxdb2 openssl' ]] || {
      printf 'apt %s\n' "$*" >> "$c/package-payload"
      return 96
    }
    printf 'packages\n' >> "$c/fresh-events"
    [[ "$APP_FAULT" != package ]] || return 45
  }
  dpkg-query() {
    printf 'version\n' >> "$c/fresh-events"
    [[ "$*" == '-W -f=${Version} influxdb2' ]] || return 97
    [[ "$APP_FAULT" != version-query ]] || return 46
    case "$APP_FAULT" in
      version-old) printf '2.7.12-1\n' ;;
      version-empty) : ;;
      *) printf '2.8.0-1\n' ;;
    esac
  }
  dpkg() {
    if [[ "$1" == --compare-versions ]]; then
      printf '%s\n' "$*" >> "$c/version-comparisons"
      command dpkg "$@"
    else
      scrutiny_base_dpkg "$@"
    fi
  }
  curl() {
    local output='' format='' url='' body
    while (($#)); do
      case "$1" in
        -o)
          output=$2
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
    # Keep the actual selector and its response identity checks. Add only the
    # controlled frontend asset to the transport's ordinary release object.
    body=$(scrutiny_base_curl "$url") || {
      local status=$?
      printf '%s' "$body"
      return "$status"
    }
    body=$(jq 'if (.tag_name | type) != "string" then . else .assets += [{name:"scrutiny-web-frontend.tar.gz",browser_download_url:("https://fixture.invalid/" + .tag_name + "/frontend/scrutiny-web-frontend.tar.gz")}] end' <<< "$body") || return $?
    # An update also looks its executable up by tag. Only the frontend lookup, which
    # follows the executable download, may answer with another release.
    if [[ "$APP_FAULT" == frontend-wrong-tag && "$url" == */releases/tags/* && -s "$c/downloads" ]]; then
      body=$(jq '.tag_name="v9.0.0"' <<< "$body") || return $?
    fi
    if [[ -n "$output" ]]; then printf '%s' "$body" > "$output"; else printf '%s' "$body"; fi
    [[ -z "$format" ]] || printf 200
  }
  curl_download() {
    local destination=$1 url=$2 tail tag component asset
    if [[ "$url" != */frontend/scrutiny-web-frontend.tar.gz ]]; then
      printf 'raw\n' >> "$c/fresh-events"
      if [[ "$APP_FAULT" == cleanup-transport ]]; then
        APP_FAULT=transport scrutiny_base_curl_download "$@"
        return $?
      fi
      if [[ "$APP_FAULT" == raw-empty ]]; then
        printf '%s\n' "$url" >> "$c/downloads"
        : > "$destination"
        return
      fi
      scrutiny_base_curl_download "$@"
      return $?
    fi
    printf '%s\n' "$url" >> "$c/downloads"
    printf 'frontend\n' >> "$c/fresh-events"
    case "$APP_FAULT" in
      frontend-transport) return 22 ;;
      frontend-partial)
        printf 'par' > "$destination"
        stat -c 'partial-bytes=%s' "$destination" >> "$c/partial-writes"
        return 22
        ;;
      frontend-corrupt)
        printf 'corrupt archive\n' > "$destination"
        return
        ;;
    esac
    tail=${url#https://fixture.invalid/}
    IFS=/ read -r tag component asset <<< "$tail"
    command cp -- "$c/frontend/$tag.tar.gz" "$destination"
  }
  cp() {
    local source=${*: -2:1} destination=${!#}
    if [[ "$destination" == /opt/scrutiny/* && "$*" == *'/deploy-source.'*'/payload/'* ]]; then
      if [[ "$scrutiny_runtime_copy_seen" == 0 ]]; then printf 'runtime\n' >> "$c/fresh-events"; fi
      scrutiny_runtime_copy_seen=1
      if [[ "$APP_FAULT" == runtime-publish || "$APP_FAULT" == rollback ]]; then
        # An update's failed copy also leaves new files behind for the rollback.
        if [[ "$APP_ROLE" == update ]]; then command cp "$@"; fi
        return 47
      fi
    fi
    if [[ "$source" == */home/.scrutiny-web && "$destination" == "$c/home/.scrutiny-marker."* ]]; then
      [[ "$APP_FAULT" != marker-copy ]] || return 59
      if [[ "$APP_FAULT" == marker-empty ]]; then
        : > "$destination"
        return
      fi
    fi
    command cp "$@"
  }
  mv() {
    local source=${*: -2:1} destination=${!#}
    [[ "$APP_FAULT" != rollback || "$1" != -n ]] || return 1
    if [[ "$APP_FAULT" == publish-binary && "$source" == */.asset-file.* && "$destination" == */runtime/"$release_member" ]]; then
      printf 'publish-binary\n' >> "$c/publication-faults"
      return 43
    fi
    if [[ "$source" == "$c/home/.scrutiny-marker."* && "$destination" == "$c/home/.scrutiny-web" ]]; then
      printf 'marker\n' >> "$c/fresh-events"
      [[ "$APP_FAULT" != marker ]] || return 48
    fi
    if [[ "$source" == /opt/scrutiny/config/.scrutiny.yaml.* && "$destination" == /opt/scrutiny/config/scrutiny.yaml ]]; then
      printf 'config\n' >> "$c/fresh-events"
      [[ "$APP_FAULT" != config-publish ]] || return 49
    fi
    scrutiny_base_mv "$@"
  }
  chmod() {
    if [[ "${!#}" == /opt/scrutiny/config/.scrutiny.yaml.* && "$APP_FAULT" == config-mode ]]; then return 50; fi
    command chmod "$@"
  }
  cat() {
    if [[ "$#" == 0 && "$APP_FAULT" == config-write ]]; then
      command cat > /dev/null
      return 60
    fi
    command cat "$@"
  }
  openssl() {
    printf '%s\n' "$*" >> "$c/entropy-argv"
    case "$*" in
      'rand -hex 32')
        printf 'password\n' >> "$c/fresh-events"
        [[ "$APP_FAULT" != password ]] || return 51
        if [[ "$APP_FAULT" == password-malformed ]]; then printf 'bad\n'; else cat "$c/password"; fi
        ;;
      'rand -hex 64')
        printf 'token\n' >> "$c/fresh-events"
        [[ "$APP_FAULT" != token ]] || return 52
        if [[ "$APP_FAULT" == token-malformed ]]; then printf 'bad\n'; else cat "$c/token"; fi
        ;;
      *) return 97 ;;
    esac
  }
  systemctl() {
    if [[ "$APP_ROLE" == update ]]; then
      scrutiny_update_service "$@"
      return $?
    fi
    # The inherited Scrutiny consumer records its own successful start call.
    if [[ "$*" != 'enable -q --now scrutiny' || "$APP_FAULT" == service-scrutiny ]]; then
      printf '%s\n' "$*" >> "$c/services"
    fi
    case "$*" in
      daemon-reload)
        printf 'reload\n' >> "$c/fresh-events"
        [[ "$APP_FAULT" != service-reload ]] || return 53
        ;;
      'enable -q --now influxdb')
        printf 'influx-start\n' >> "$c/fresh-events"
        [[ "$APP_FAULT" != service-influx ]] || return 54
        : > "$c/influx-started"
        ;;
      'enable -q --now scrutiny')
        printf 'scrutiny-start\n' >> "$c/fresh-events"
        [[ -f "$c/influx-started" ]] || return 97
        [[ "$APP_FAULT" != service-scrutiny ]] || return 55
        # The inherited model executes the generated unit's exact path and argv.
        scrutiny_base_systemctl "$@" || return $?
        ;;
      *) return 97 ;;
    esac
  }
  # Override the inherited link logger only for the private relative link.
  ln() {
    printf '%s\n' "$*" >> "$c/links"
    [[ "$APP_FAULT" != runtime-link ]] || return 58
    command ln "$@"
  }
  rm() {
    # Only removal of the stage itself fails, not of the helpers' files inside it.
    if [[ "$APP_FAULT" == cleanup* && "${!#}" =~ ^"$c/tmp/scrutiny-runtime."[^/]+$ ]]; then return 56; fi
    command rm "$@"
  }
  [[ "$APP_FAULT" != trace ]] || set -x
}

# InfluxDB is a prerequisite, so only its event is recorded. Scrutiny's own calls go
# through the recovery observer, and a start runs the unit's literal command.
scrutiny_update_service() {
  local -a command=()
  case "$*" in
    'is-active --quiet scrutiny') runtime_hooks_recovery_service "$@" ;;
    daemon-reload)
      printf 'reload\n' >> "$c/fresh-events"
      [[ "$APP_FAULT" != service-reload ]] || return 53
      ;;
    'enable -q --now influxdb')
      printf 'influx-start\n' >> "$c/fresh-events"
      [[ "$APP_FAULT" != service-influx ]] || return 54
      ;;
    'stop scrutiny')
      printf 'stop\n' >> "$c/fresh-events"
      [[ "$APP_FAULT" != service-stop ]] || return 57
      runtime_hooks_recovery_service "$@"
      ;;
    'start scrutiny')
      printf 'start\n' >> "$c/fresh-events"
      [[ "$APP_FAULT" != service-scrutiny ]] || return 55
      runtime_hooks_recovery_service "$@" || return $?
      read -r -a command <<< "$(sed -n 's/^ExecStart=//p' "$c/etc/systemd/system/scrutiny.service")"
      printf '%s\n' "${command[0]}" > "$c/started-path"
      "${command[@]}" > "$c/started-consumer"
      ;;
    *) return 97 ;;
  esac
}

runtime_hooks_model() {
  release_executable_model
  scrutiny_model
}

# Literal units: "flag" and "plain" are what older versions of the script wrote.
scrutiny_fixture_unit() {
  local after=network.target wants='' arguments='--config /opt/scrutiny/config/scrutiny.yaml'
  case "$1" in
    flag) arguments='--port 80' ;;
    plain) ;;
    current | current-yml)
      after='network.target influxdb.service' wants=$'Wants=influxdb.service\n'
      [[ "$1" != current-yml ]] || arguments='--config /opt/scrutiny/config/scrutiny.yml'
      ;;
    *) return 65 ;;
  esac
  printf '[Unit]\nDescription=Scrutiny Web UI\nAfter=%s\n%s\n[Service]\nType=simple\nUser=root\nExecStart=/opt/scrutiny/scrutiny-web start %s\nRestart=always\nRestartSec=5\n\n[Install]\nWantedBy=multi-user.target\n' "$after" "$wants" "$arguments"
}

# The literal configuration the second version wrote, with a selectable port.
scrutiny_fixture_old_config() {
  printf 'version: 1\nweb:\n  listen:\n    port: %s\n    host: 0.0.0.0\n  database:\n    location: /opt/scrutiny/config/scrutiny.db\n' "$1"
}

# Turns the inherited configured install into the named older layout. scrutiny_setup
# marks layouts that must gain InfluxDB and a configuration, scrutiny_unit_after the
# unit an update must leave (empty: the installed one, unchanged).
scrutiny_layout_setup() {
  local root="$c/opt/scrutiny" unit="$c/etc/systemd/system/scrutiny.service" installed=v1.0.0 state=active
  local has_config=yes has_web=yes written=''
  local -a replaced=("$root/$release_member" "$root/scrutiny-web")
  scrutiny_setup=no scrutiny_unit_after='' scrutiny_argv='start --config /opt/scrutiny/config/scrutiny.yaml'
  [[ "$release_scenario" != no-update ]] || installed=v2.0.0
  case "$scrutiny_layout" in
    configured) scrutiny_argv=--operator-option ;;
    stopped) scrutiny_argv=--operator-option state=inactive ;;
    no-frontend) scrutiny_argv=--operator-option has_web=no ;;
    current) written=current ;;
    first-stock) written=flag scrutiny_unit_after=current scrutiny_setup=yes has_config=no has_web=no state=inactive ;;
    second-stock) written=plain scrutiny_unit_after=current scrutiny_setup=yes has_web=no state=inactive ;;
    edited-config) written=plain scrutiny_unit_after=current has_web=no state=inactive ;;
    old-flag) written=flag scrutiny_unit_after=current state=inactive ;;
    no-config) written=current scrutiny_setup=yes has_config=no state=inactive ;;
    drop-in) written=flag scrutiny_unit_after=current has_config=no ;;
    yml)
      written=flag scrutiny_unit_after=current-yml state=inactive
      scrutiny_argv='start --config /opt/scrutiny/config/scrutiny.yml'
      ;;
    *) return 65 ;;
  esac
  if [[ -n "$written" ]]; then
    scrutiny_fixture_unit "$written" > "$unit"
    cp -p "$unit" "$c/unit-before"
  fi
  # The inherited check expects the unit unchanged; repaired units have their own.
  if [[ -n "$scrutiny_unit_after" ]]; then mv "$c/unit-before" "$c/unit-old"; fi
  if [[ "$scrutiny_layout" == drop-in ]]; then
    mkdir "$unit.d"
    printf '[Service]\nEnvironment=SCRUTINY_WEB_LISTEN_PORT=80\n' > "$unit.d/override.conf"
  fi
  if [[ "$has_config" == no ]]; then rm "$root/config/scrutiny.yaml" "$c/config-before"; fi
  case "$scrutiny_layout" in
    second-stock)
      scrutiny_fixture_old_config 80 > "$root/config/scrutiny.yaml"
      chmod 0644 "$root/config/scrutiny.yaml"
      rm "$c/config-before"
      cp "$root/config/scrutiny.yaml" "$c/old-config"
      ;;
    edited-config)
      # One changed line makes it the operator's file.
      scrutiny_fixture_old_config 8080 > "$root/config/scrutiny.yaml"
      cp "$root/config/scrutiny.yaml" "$c/config-before"
      ;;
  esac
  if [[ "$scrutiny_layout" == yml ]]; then
    mv "$root/config/scrutiny.yaml" "$root/config/scrutiny.yml"
    mv "$c/config-before" "$c/yml-before"
  fi
  # The first version also put its collector here. No release ships it or old chunks.
  printf 'installed collector\n' > "$root/scrutiny-collector"
  if [[ "$has_web" == yes ]]; then
    mkdir "$root/web"
    printf 'INDEX installed %s\n' "$installed" > "$root/web/index.html"
    printf 'ASSET installed %s\n' "$installed" > "$root/web/app.js"
    printf 'old chunk\n' > "$root/web/chunk-old.js"
    cp "$root/web/index.html" "$c/index-before"
    replaced+=("$root/web")
  fi
  runtime_hooks_recovery_setup scrutiny "$state" "${replaced[@]}"
}

runtime_hooks_setup() {
  scrutiny_base_runtime_hooks_setup
  scrutiny_setup=yes scrutiny_argv='start --config /opt/scrutiny/config/scrutiny.yaml'
  if [[ "$role" == update ]]; then scrutiny_layout_setup; fi
  local tag architecture tree path
  for path in fresh-events repositories version-comparisons entropy-argv; do : > "$c/$path"; done
  printf '%064d\n' 123456789 > "$c/password"
  printf '%0128d\n' 987654321 > "$c/token"
  printf '600\n' > "$c/config-mode"
  chmod 0600 "$c/password" "$c/token"
  mkdir -p "$c/frontend"
  for tag in v1.5.0 v2.0.0 v9.0.0; do
    tree="$c/frontend/$tag/dist"
    mkdir -p "$tree/config"
    printf 'INDEX %s\n' "$tag" > "$tree/index.html"
    printf 'ASSET %s\n' "$tag" > "$tree/app.js"
    printf 'incoming config must stay under web\n' > "$tree/config/scrutiny.yaml"
    case "$release_scenario" in
      frontend-missing) rm "$tree/index.html" ;;
      frontend-empty) : > "$tree/index.html" ;;
      frontend-link)
        rm "$tree/index.html"
        ln -s app.js "$tree/index.html"
        ;;
    esac
    tar -czf "$c/frontend/$tag.tar.gz" -C "$c/frontend/$tag" dist
    for architecture in amd64 arm64; do
      # Append a controlled config/frontend reader to the raw fixture. It checks
      # the exact native-shaped inputs, without claiming upstream onboarding.
      printf '[[ "$*" == %q ]] || exit 97\n' "$scrutiny_argv" >> "$c/payload/$tag/$architecture/executable"
      if [[ "$scrutiny_setup" == no ]]; then
        printf 'cat /opt/scrutiny/web/index.html\n' >> "$c/payload/$tag/$architecture/executable"
        continue
      fi
      declare -f scrutiny_fixture_config_read >> "$c/payload/$tag/$architecture/executable"
      printf 'scrutiny_fixture_config_read /opt/scrutiny /opt/scrutiny/config/scrutiny.yaml "$(cat %q)"\n' "$c/config-mode" >> "$c/payload/$tag/$architecture/executable"
    done
  done
  if [[ "$release_scenario" == config-nonregular ]]; then
    ln -s "$c/external/credential" "$c/opt/scrutiny/config/scrutiny.yaml"
  fi
}

runtime_hooks_expected() {
  scrutiny_base_runtime_hooks_expected
  case "$fault" in
    repository) expected=44 ;;
    package) expected=45 ;;
    version-query) expected=46 ;;
    version-old | version-empty | password-malformed | token-malformed | config-nonregular) expected=65 ;;
    frontend-transport | frontend-partial | cleanup-transport) expected=250 ;;
    frontend-corrupt | raw-empty) expected=251 ;;
    frontend-missing | frontend-empty | frontend-link | runtime-publish | rollback) expected=252 ;;
    frontend-wrong-tag) expected=250 ;;
    marker) expected=48 ;;
    marker-empty) expected=252 ;;
    marker-copy) expected=59 ;;
    config-publish) expected=49 ;;
    config-mode) expected=50 ;;
    config-write) expected=60 ;;
    password) expected=51 ;;
    token) expected=52 ;;
    service-reload) expected=53 ;;
    service-influx) expected=54 ;;
    service-scrutiny) expected=55 ;;
    service-stop) expected=57 ;;
    cleanup) expected=56 ;;
    runtime-link) expected=58 ;;
  esac
}

runtime_hooks_failure_services_assert() {
  if [[ "$role:$fault" == update:cleanup ]]; then
    # The new release is complete; only its temporary files could not be removed.
    check "$(cat "$c/recovery-state")" active "$app/$variant completed release runs despite the failed cleanup"
    check "$(tail -n 1 "$c/started-consumer")" "INDEX $release_tag" "$app/$variant service runs the new release"
  elif [[ "$role" == update ]]; then
    scrutiny_base_runtime_hooks_failure_services_assert
  fi
  # Fresh service failures may follow a completed InfluxDB start. The exact
  # permitted prefix is asserted below, rather than treating every start as wrong.
}

scrutiny_fresh_privacy_assert() {
  local secret log leaked=0
  for secret in password token; do
    for log in output build.log errors.log fresh-retry-output fresh-retry.log fresh-retry-errors.log; do
      [[ ! -f "$c/$log" ]] || ! grep -Fq -f "$c/$secret" "$c/$log" || leaked=1
    done
  done
  check "$leaked" 0 "$app/$variant no generated credential in output/logs"
}

scrutiny_fresh_retry_assert() {
  local retry=0 observed=0
  chmod 0640 "$c/opt/scrutiny/config/scrutiny.yaml"
  cp -p "$c/opt/scrutiny/config/scrutiny.yaml" "$c/yaml-before-retry"
  stat -c '%a:%i' "$c/opt/scrutiny/config/scrutiny.yaml" > "$c/yaml-metadata"
  printf '640\n' > "$c/config-mode"
  # The install bundle self-deletes. Regeneration is a new cold fresh-hook retry,
  # deliberately with a failing entropy producer that must never be reached.
  rm -- "$c/generated"
  : > "$c/fresh-events"
  : > "$c/services"
  : > "$c/entropy-argv"
  runtime_hooks_invoke install password "$c/fresh-retry-output" "$c/fresh-retry.log" "$c/fresh-retry-errors.log" || retry=$?
  check "$retry" 0 "$app/$variant fresh retry preserves existing credentials"
  check "$(cmp -s "$c/yaml-before-retry" "$c/opt/scrutiny/config/scrutiny.yaml" && printf same || printf changed)" same "$app/$variant complete YAML and secret values retained"
  check "$(stat -c '%a:%i' "$c/opt/scrutiny/config/scrutiny.yaml")" "$(cat "$c/yaml-metadata")" "$app/$variant existing YAML mode and inode retained"
  check "$(stat -c %s "$c/entropy-argv")" 0 "$app/$variant retry never regenerates credentials"
  check "$(cat "$c/fresh-events")" $'repository\npackages\nversion\nraw\nfrontend\nruntime\nmarker\nreload\ninflux-start\nscrutiny-start' "$app/$variant retry reuses config before ordered start"
  scrutiny_fixture_config_read "$c/opt/scrutiny" "$c/opt/scrutiny/config/scrutiny.yaml" 640 > "$c/retry-observed" || observed=$?
  check "$observed" 0 "$app/$variant retry controlled config/frontend read"
  check "$(tail -n 4 "$c/started-consumer")" "$(cat "$c/retry-observed")" "$app/$variant retry service consumes retained inputs"
}

scrutiny_fresh_failure_order_assert() {
  local events='' prefix=$'repository\npackages\nversion'
  local runtime="$prefix"$'\nraw\nfrontend\nruntime'
  local configured="$runtime"$'\nmarker\npassword\ntoken\nconfig'
  case "$fault" in
    version-producer) events='' ;;
    repository) events=repository ;;
    package) events=$'repository\npackages' ;;
    version-query | version-old | version-empty | arch-failure | unsupported) events="$prefix" ;;
    transport | partial | raw-empty | publish-binary | cleanup-transport | frontend-wrong-tag) events="$prefix"$'\nraw' ;;
    frontend-* | runtime-link | marker-copy | marker-empty) events="$prefix"$'\nraw\nfrontend' ;;
    runtime-publish) events="$runtime" ;;
    marker | cleanup | config-nonregular) events="$runtime"$'\nmarker' ;;
    password*) events="$runtime"$'\nmarker\npassword' ;;
    token* | config-write | config-mode) events="$runtime"$'\nmarker\npassword\ntoken' ;;
    config-publish) events="$configured" ;;
    service-reload) events="$configured"$'\nreload' ;;
    service-influx) events="$configured"$'\nreload\ninflux-start' ;;
    service-scrutiny) events="$configured"$'\nreload\ninflux-start\nscrutiny-start' ;;
    *) return 65 ;;
  esac
  check "$(cat "$c/fresh-events")" "$events" "$app/$variant failure stops at its exact boundary"
}

scrutiny_fresh_assert() {
  local published=no marked=no configured=no services='' latest=1 tags=1 consumer_status=0
  release_executable_state_assert
  if [[ "$fault" == none || "$fault" == trace || "$fault" == yaml-retry ]]; then
    published=yes marked=yes configured=yes
    services=$'daemon-reload\nenable -q --now influxdb\nenable -q --now scrutiny'
  fi
  case "$fault" in
    marker) published=yes ;;
    cleanup | password* | token* | config-*) published=yes marked=yes ;;
    service-*) published=yes marked=yes configured=yes ;;
  esac
  case "$fault" in
    service-reload) services=daemon-reload ;;
    service-influx) services=$'daemon-reload\nenable -q --now influxdb' ;;
    service-scrutiny) services=$'daemon-reload\nenable -q --now influxdb\nenable -q --now scrutiny' ;;
  esac
  check "$(cat "$c/services")" "$services" "$app/$variant exact ordered service effects"
  if [[ "$published" == yes ]]; then
    check "$(cmp -s "$c/payload/$release_tag/$release_arch/executable" "$c/opt/scrutiny/$release_member" && printf same || printf changed)" same "$app/$variant selected raw bytes"
    check "$(stat -c %a "$c/opt/scrutiny/$release_member")" 755 "$app/$variant raw executable mode"
    check "$(readlink "$c/opt/scrutiny/scrutiny-web")" "$release_member" "$app/$variant relative runtime link"
    check "$(cat "$c/opt/scrutiny/web/index.html")" "INDEX $release_tag" "$app/$variant selected frontend index"
    check "$(cat "$c/opt/scrutiny/web/app.js")" "ASSET $release_tag" "$app/$variant selected frontend asset"
    check "$(cat "$c/opt/scrutiny/web/config/scrutiny.yaml")" 'incoming config must stay under web' "$app/$variant release defaults confined to frontend projection"
    check "$(head -n 1 "$c/downloads")" "https://fixture.invalid/$release_tag/$release_arch/$(release_executable_asset "$release_arch" "$release_tag")" "$app/$variant original architecture-specific raw asset"
  else
    check "$(cmp -s "$c/executable-before" "$c/opt/scrutiny/$release_member" && printf same || printf changed)" same "$app/$variant runtime failure preserves previous executable"
    check "$(test -e "$c/opt/scrutiny/web" && printf present || printf absent)" absent "$app/$variant incomplete runtime not published"
    check "$(readlink "$c/opt/scrutiny/scrutiny-web")" "/opt/scrutiny/$release_member" "$app/$variant failed runtime leaves previous consumer link"
    "$c/opt/scrutiny/$release_member" > "$c/direct-consumer" || consumer_status=$?
    check "$consumer_status" 0 "$app/$variant previous executable remains invocable"
    check "$(cmp -s "$c/consumer-before" "$c/direct-consumer" && printf same || printf changed)" same "$app/$variant retained consumer reads previous bytes and persistent inputs"
  fi
  if [[ "$marked" == yes ]]; then
    check "$(cat "$c/home/.scrutiny-web")" "${release_tag#v}" "$app/$variant main marker published"
  else
    check "$(cmp -s "$c/marker-before" "$c/home/.scrutiny-web" && printf same || printf changed)" same "$app/$variant previous marker retained"
  fi
  check "$(test -e "$c/home/.scrutiny-frontend" && printf present || printf absent)" absent "$app/$variant frontend marker remains private"
  if [[ "$configured" == yes ]]; then
    local config_status=0
    scrutiny_fixture_config_read "$c/opt/scrutiny" "$c/opt/scrutiny/config/scrutiny.yaml" 600 > "$c/config-observed" || config_status=$?
    check "$config_status" 0 "$app/$variant controlled configuration/frontend read"
  elif [[ "$fault" == config-nonregular ]]; then
    check "$(readlink "$c/opt/scrutiny/config/scrutiny.yaml")" "$c/external/credential" "$app/$variant nonregular config refused without replacement"
  else
    check "$(test -e "$c/opt/scrutiny/config/scrutiny.yaml" && printf present || printf absent)" absent "$app/$variant failed path never publishes configuration"
  fi
  [[ "$release_scenario" != pinned ]] || {
    latest=0
    tags=2
  }
  case "$fault" in
    repository | package | version-* | arch-failure | unsupported) latest=0 tags=0 ;;
    transport | partial | publish-binary | raw-empty | cleanup-transport) tags=0 ;;
  esac
  check "$(grep -c '/releases/latest$' "$c/requests" || true)" "$latest" "$app/$variant single main latest selection"
  check "$(grep -c "/releases/tags/$release_tag\$" "$c/requests" || true)" "$tags" "$app/$variant frontend consumes main raw tag"
  check "$(grep -c '/v9.0.0/' "$c/downloads" || true)" 0 "$app/$variant no moving-latest frontend"
  release_executable_identity_assert 'real main application identity'
  if [[ "$expected" == 0 ]]; then
    check "$(cat "$c/started-path")" /opt/scrutiny/scrutiny-web "$app/$variant actual unit path consumed"
    head -n "$(wc -l < "$c/consumer-selected")" "$c/started-consumer" > "$c/started-persistent"
    check "$(cmp -s "$c/consumer-selected" "$c/started-persistent" && printf same || printf changed)" same "$app/$variant inherited raw consumer and persistent inputs"
    check "$(tail -n 4 "$c/started-consumer")" "$(cat "$c/config-observed")" "$app/$variant controlled executable reads published runtime/config"
    check "$(cat "$c/fresh-events")" $'repository\npackages\nversion\nraw\nfrontend\nruntime\nmarker\npassword\ntoken\nconfig\nreload\ninflux-start\nscrutiny-start' "$app/$variant ordered prerequisites and publication before service"
    check "$(cat "$c/repositories")" 'influxdb https://repos.influxdata.com/influxdata-archive.key https://repos.influxdata.com/debian stable main' "$app/$variant existing repository contract"
    check "$(cat "$c/packages")" 'install -y influxdb2 openssl' "$app/$variant only dependency packages installed"
    check "$(cat "$c/version-comparisons")" '--compare-versions 2.8.0-1 ge 2.8.0' "$app/$variant InfluxDB version admitted"
    check "$(cat "$c/entropy-argv")" $'rand -hex 32\nrand -hex 64' "$app/$variant independent entropy lengths"
    check "$(grep -E '^(After|Wants|ExecStart|User|Restart|RestartSec)=' "$c/etc/systemd/system/scrutiny.service")" $'After=network.target influxdb.service\nWants=influxdb.service\nUser=root\nExecStart=/opt/scrutiny/scrutiny-web start --config /opt/scrutiny/config/scrutiny.yaml\nRestart=always\nRestartSec=5' "$app/$variant original service contract plus local dependency"
  else
    scrutiny_fresh_failure_order_assert
    check "$(grep -c 'Created Service' "$c/output" || true)" 0 "$app/$variant failure prevents final success"
    check "$(test -e "$c/started-consumer" && printf present || printf absent)" absent "$app/$variant failed hook never completes consumer"
  fi
  case "$fault" in
    partial | frontend-partial) check "$(cat "$c/partial-writes")" partial-bytes=3 "$app/$variant failed transfer wrote partial bytes" ;;
    publish-binary) check "$(cat "$c/publication-faults")" publish-binary "$app/$variant actual raw publisher fault reached" ;;
    version-producer) check "$(cat "$c/version-producer")" 'Scrutiny latest' "$app/$variant identity failure precedes dependency effects" ;;
  esac
  if [[ "$fault" == cleanup* ]]; then
    check "$(find "$c/tmp" -maxdepth 1 -name 'scrutiny-runtime.*' | wc -l)" 1 "$app/$variant failed cleanup retains owned stage"
    # The error handler also prints the log tail, which repeats the message as "[ERROR] ...".
    check "$(grep 'Scrutiny runtime stage retained at' "$c/output" | grep -vcF '[ERROR]' || true)" 1 "$app/$variant retained stage reported"
  else
    check "$(find "$c/tmp" -maxdepth 1 -name 'scrutiny-runtime.*' | wc -l)" 0 "$app/$variant runtime stage retired"
  fi
  check "$(find "$c/home" "$c/opt/scrutiny/config" -maxdepth 1 \( -name '.scrutiny-marker.*' -o -name '.scrutiny.yaml.*' \) | wc -l)" 0 "$app/$variant owned publication files retired"
  if [[ "$release_scenario" == yaml-retry && "$rc" == 0 ]]; then scrutiny_fresh_retry_assert; fi
  scrutiny_fresh_privacy_assert
}

# Every step a layout needs, in order. A failure must stop right after its own.
scrutiny_update_events() {
  local events='' last=''
  if [[ "$release_scenario:$scrutiny_layout" == no-update:configured || "$release_scenario:$scrutiny_layout" == no-update:current ]]; then return 0; fi
  if [[ "$scrutiny_setup" == yes ]]; then events=$'repository\npackages\nversion\ninflux-start\npassword\ntoken\nconfig\n'; fi
  if [[ -n "$scrutiny_unit_after" ]]; then events+=$'reload\n'; fi
  events+=$'raw\nfrontend\nstop\nruntime\nmarker\nstart'
  case "$fault" in
    none) last=start ;;
    version-producer | checker* | malformed | arch-failure | unsupported) return 0 ;;
    repository | password | token | marker) last=$fault ;;
    package) last=packages ;;
    version-old) last=version ;;
    service-influx) last=influx-start ;;
    config-publish) last=config ;;
    service-reload) last=reload ;;
    transport | partial | raw-empty | publish-binary) last=raw ;;
    frontend-wrong-tag) last=raw ;;
    frontend-* | runtime-link | marker-copy | marker-empty) last=frontend ;;
    service-stop) last=stop ;;
    runtime-publish | rollback) last=runtime ;;
    cleanup) last=marker ;;
    service-scrutiny) last=start ;;
    *) return 65 ;;
  esac
  sed "/^$last\$/q" <<< "$events"
  # A service that was running comes back on its restored files or the complete new ones.
  if [[ "$fault" == runtime-publish || "$fault" == cleanup ]] && [[ "$(cat "$c/recovery-initial")" == active ]]; then printf 'start\n'; fi
}

# Files an update never owns, whatever its outcome.
scrutiny_update_kept_assert() {
  release_executable_state_assert
  check "$(cat "$c/opt/scrutiny/scrutiny-collector")" 'installed collector' "$app/$variant files the release does not ship are kept"
  if [[ -f "$c/index-before" ]]; then
    check "$(cat "$c/opt/scrutiny/web/chunk-old.js")" 'old chunk' "$app/$variant frontend files the release does not ship are kept"
  fi
  if [[ -f "$c/yml-before" ]]; then
    check "$(cmp -s "$c/yml-before" "$c/opt/scrutiny/config/scrutiny.yml" && printf same || printf changed)" same "$app/$variant alternative configuration preserved"
  fi
  if [[ "$scrutiny_setup" == no ]]; then
    check "$(stat -c %s "$c/packages")" 0 "$app/$variant no InfluxDB package"
    check "$(stat -c %s "$c/entropy-argv")" 0 "$app/$variant no generated credentials"
    if [[ ! -f "$c/config-before" ]]; then
      check "$(test -e "$c/opt/scrutiny/config/scrutiny.yaml" && printf present || printf absent)" absent "$app/$variant no generated configuration"
    fi
  fi
}

# The outcome of a completed update or retry: one release, its settings and its unit.
scrutiny_updated_assert() {
  local root="$c/opt/scrutiny" config_status=0
  scrutiny_update_kept_assert
  check "$(cmp -s "$c/payload/$release_tag/$release_arch/executable" "$root/$release_member" && printf same || printf changed)" same "$app/$variant selected raw bytes"
  check "$(stat -c %a "$root/$release_member")" 755 "$app/$variant raw executable mode"
  check "$(readlink "$root/scrutiny-web")" "$release_member" "$app/$variant relative runtime link"
  check "$(cat "$root/web/index.html" "$root/web/app.js")" "INDEX $release_tag"$'\n'"ASSET $release_tag" "$app/$variant frontend of the same release"
  check "$(cat "$c/home/.scrutiny-web")" "${release_tag#v}" "$app/$variant release marker"
  check "$(test -e "$c/home/.scrutiny-frontend" && printf present || printf absent)" absent "$app/$variant frontend marker remains private"
  check "$(grep -c '/v9.0.0/' "$c/downloads" || true)" 0 "$app/$variant no moving-latest download"
  if [[ -n "$scrutiny_unit_after" ]]; then
    check "$(cat "$c/etc/systemd/system/scrutiny.service")" "$(scrutiny_fixture_unit "$scrutiny_unit_after")" "$app/$variant old stock unit replaced"
  fi
  check "$(cat "$c/started-path")" /opt/scrutiny/scrutiny-web "$app/$variant unit starts the published path"
  check "$(head -n "$(wc -l < "$c/consumer-selected")" "$c/started-consumer")" "$(cat "$c/consumer-selected")" "$app/$variant service runs the selected release on kept data"
  if [[ "$scrutiny_setup" == yes ]]; then
    scrutiny_fixture_config_read "$root" "$root/config/scrutiny.yaml" 600 > "$c/config-observed" || config_status=$?
    check "$config_status" 0 "$app/$variant complete private configuration"
    check "$(tail -n 4 "$c/started-consumer")" "$(cat "$c/config-observed")" "$app/$variant service reads the new configuration and frontend"
    check "$(sort -u "$c/packages")" 'install -y influxdb2 openssl' "$app/$variant InfluxDB installed"
  else
    check "$(tail -n 1 "$c/started-consumer")" "INDEX $release_tag" "$app/$variant service reads the new frontend"
  fi
  check "$(cat "$c/recovery-state")" active "$app/$variant service running"
}

scrutiny_update_assert() {
  local latest=1 tags=2 services='' event configured=no config index root="$c/opt/scrutiny"
  check "$(cat "$c/fresh-events")" "$(scrutiny_update_events)" "$app/$variant exact ordered steps"
  while read -r event; do
    case "$event" in stop | start) services+="$event scrutiny"$'\n' ;; esac
  done <<< "$(scrutiny_update_events)"
  # Modeled failures of these calls return before the observer records them.
  case "$fault" in
    service-stop) services='' ;;
    service-scrutiny) services=$'stop scrutiny\n' ;;
  esac
  check "$(cat "$c/services")" "${services%$'\n'}" "$app/$variant exact service effects"

  case "$fault" in
    version-producer) latest=0 tags=0 ;;
    checker-one | checker22) latest=3 tags=0 ;;
    malformed | arch-failure | unsupported | repository | package | version-old | service-influx | password | token | config-publish | service-reload) tags=0 ;;
    transport | partial | raw-empty | publish-binary) tags=1 ;;
  esac
  [[ -n "$(scrutiny_update_events)" || "$fault" != none ]] || tags=0
  if [[ "$release_scenario" == pinned ]]; then latest=0 tags=3; fi
  check "$(grep -c '/releases/latest$' "$c/requests" || true)" "$latest" "$app/$variant single latest selection"
  check "$(grep -c "/releases/tags/$release_tag\$" "$c/requests" || true)" "$tags" "$app/$variant executable and frontend use the selected tag"

  if [[ "$expected" == 0 && "$tags" != 0 ]]; then
    scrutiny_updated_assert
    check "$(grep -c 'Updated successfully!' "$c/output" || true)" 1 "$app/$variant reports the completed update"
  else
    scrutiny_update_kept_assert
    check "$(grep -c 'Updated successfully!' "$c/output" || true)" 0 "$app/$variant no success message"
    check "$(cat "$c/home/.scrutiny-web")" "$([[ "$fault" == cleanup || "$fault" == service-scrutiny ]] && printf %s "${release_tag#v}" || cat "$c/marker-before")" "$app/$variant marker matches the completed publication"
    case "$fault" in
      marker | cleanup | service-scrutiny)
        check "$(cat "$root/web/index.html")" "INDEX $release_tag" "$app/$variant complete new frontend"
        check "$(cmp -s "$c/payload/$release_tag/$release_arch/executable" "$root/$release_member" && printf same || printf changed)" same "$app/$variant complete new executable"
        ;;
      rollback)
        check "$(find "$root" -maxdepth 1 -name '.deploy-aside.*' | wc -l)" 1 "$app/$variant previous files retained for repair"
        check "$(grep -q 'previous Scrutiny files are not intact' "$c/output" && printf yes || printf no)" yes "$app/$variant explains the stopped service"
        ;;
      *)
        index=$(cat "$root/web/index.html" 2> /dev/null) || index=absent
        check "$(cmp -s "$c/executable-before" "$root/$release_member" && printf same || printf changed)" same "$app/$variant previous executable retained"
        check "$index" "$(if [[ -f "$c/index-before" ]]; then cat "$c/index-before"; else printf absent; fi)" "$app/$variant previous frontend retained"
        check "$(readlink "$root/scrutiny-web")" "/opt/scrutiny/$release_member" "$app/$variant previous link retained"
        ;;
    esac
    if [[ "$scrutiny_setup" == yes ]]; then
      case "$fault" in repository | package | version-old | service-influx | password | token | config-publish) ;; *) configured=yes ;; esac
      config=no
      if [[ -f "$root/config/scrutiny.yaml" ]] && ! cmp -s "$c/old-config" "$root/config/scrutiny.yaml"; then config=yes; fi
      check "$config" "$configured" "$app/$variant configuration only follows a running InfluxDB"
    fi
    if [[ -f "$c/old-config" && "$configured" == no ]]; then
      check "$(cmp -s "$c/old-config" "$root/config/scrutiny.yaml" && printf same || printf changed)" same "$app/$variant old configuration still marks the unfinished install"
    fi
    if [[ -f "$c/unit-old" && "$configured" == no && "$scrutiny_setup" == yes ]]; then
      check "$(cat "$c/etc/systemd/system/scrutiny.service")" "$(cat "$c/unit-old")" "$app/$variant old unit still marks the unfinished install"
    fi
  fi
  if [[ "$scrutiny_setup" == yes ]]; then scrutiny_fresh_privacy_assert; fi
  check "$(find "$c/home" "$root/config" "$c/etc/systemd/system" -maxdepth 1 \( -name '.scrutiny-marker.*' -o -name '.scrutiny.yaml.*' -o -name '*.new' \) | wc -l)" 0 "$app/$variant no partial files left"
  check "$(find "$c/tmp" -maxdepth 1 -name 'scrutiny-runtime.*' | wc -l)" "$([[ "$fault" == cleanup ]] && printf 1 || printf 0)" "$app/$variant runtime stage retired unless its removal failed"
  if [[ "$fault" == version-producer ]]; then check "$(cat "$c/version-producer")" 'Scrutiny latest' "$app/$variant failed identity precedes every effect"; fi
  sha256sum "$c/local/sbin/update" > "$c/updater-before-retry"
}

runtime_hooks_assert() {
  if [[ "$role" == update ]]; then
    scrutiny_update_assert
  else
    scrutiny_fresh_assert
  fi
}

runtime_hooks_retry_assert() {
  scrutiny_updated_assert
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/updater-before-retry")" "$app/$variant retry uses identical frozen updater"
  check "$(grep -c 'redoing it' "$c/retry-output" || true)" 1 "$app/$variant retained pending forces retry"
}

release_executable_variants
for architecture in amd64 arm64; do
  for scenario in repository package version-query version-old version-empty raw-empty frontend-transport frontend-partial frontend-corrupt frontend-missing frontend-empty frontend-link frontend-wrong-tag runtime-link runtime-publish marker marker-copy marker-empty password password-malformed token token-malformed config-write config-mode config-publish config-nonregular service-reload service-influx service-scrutiny cleanup cleanup-transport trace yaml-retry; do
    variants+=("$architecture:install:$scenario")
  done
done
# Older layouts, on an old release and already on the newest one.
for layout in first-stock second-stock edited-config old-flag drop-in yml no-config no-frontend current stopped; do
  variants+=("amd64:update:selected:$layout")
done
for layout in first-stock second-stock edited-config old-flag no-config no-frontend current; do
  variants+=("amd64:update:no-update:$layout")
done
for scenario in raw-empty frontend-transport frontend-partial frontend-corrupt frontend-wrong-tag runtime-link marker-copy marker-empty service-stop runtime-publish rollback marker cleanup service-scrutiny; do
  variants+=("amd64:update:$scenario")
done
for scenario in repository package version-old service-influx password token config-publish service-reload transport runtime-publish service-scrutiny; do
  variants+=("amd64:update:$scenario:first-stock")
done
for scenario in service-influx password config-publish transport; do
  variants+=("amd64:update:$scenario:second-stock")
done
variants+=(amd64:update:runtime-publish:stopped)
runtime_hooks_main "$@"
