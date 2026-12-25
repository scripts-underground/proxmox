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

# Keep inherited raw/update cases; fresh cases exercise the complete projection.
for callback in runtime_hooks_setup runtime_hooks_expected runtime_hooks_assert runtime_hooks_failure_services_assert; do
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

scrutiny_fresh_model() {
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
    body=$(scrutiny_base_curl "$url") || return $?
    body=$(jq '.assets += [{name:"scrutiny-web-frontend.tar.gz",browser_download_url:("https://fixture.invalid/" + .tag_name + "/frontend/scrutiny-web-frontend.tar.gz")}]' <<< "$body") || return $?
    if [[ "$APP_FAULT" == frontend-wrong-tag && "$url" == */releases/tags/* ]]; then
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
    if [[ "$destination" == /opt/scrutiny/ && "$*" == *'/deploy-source.'*'/payload/'* ]]; then
      if [[ "$scrutiny_runtime_copy_seen" == 0 ]]; then printf 'runtime\n' >> "$c/fresh-events"; fi
      scrutiny_runtime_copy_seen=1
      [[ "$APP_FAULT" != runtime-publish ]] || return 47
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
    if [[ "$APP_FAULT" == cleanup* && "${!#}" == "$c/tmp/scrutiny-runtime."* ]]; then return 56; fi
    command rm "$@"
  }
  [[ "$APP_FAULT" != trace ]] || set -x
}

runtime_hooks_model() {
  release_executable_model
  if [[ "$APP_ROLE" == install ]]; then scrutiny_fresh_model; fi
}

runtime_hooks_setup() {
  scrutiny_base_runtime_hooks_setup
  [[ "$role" == install ]] || return 0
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
      declare -f scrutiny_fixture_config_read >> "$c/payload/$tag/$architecture/executable"
      printf '[[ "$*" == "start --config /opt/scrutiny/config/scrutiny.yaml" ]] || exit 97\n' >> "$c/payload/$tag/$architecture/executable"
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
    frontend-missing | frontend-empty | frontend-link | runtime-publish) expected=252 ;;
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
    cleanup) expected=56 ;;
    runtime-link) expected=58 ;;
  esac
}

runtime_hooks_failure_services_assert() {
  if [[ "$role" == update ]]; then scrutiny_base_runtime_hooks_failure_services_assert; fi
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
    frontend-* | runtime-link) events="$prefix"$'\nraw\nfrontend' ;;
    runtime-publish | marker-copy | marker-empty) events="$runtime" ;;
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
    marker*) published=yes ;;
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
  check "$(grep -c '^Scrutiny|' "$c/identities" || true)" 1 "$app/$variant real main application identity"
  if [[ "$expected" == 0 ]]; then
    check "$(cat "$c/started-path")" /opt/scrutiny/scrutiny-web "$app/$variant actual unit path consumed"
    head -n "$(wc -l < "$c/consumer-selected")" "$c/started-consumer" > "$c/started-persistent"
    check "$(cmp -s "$c/consumer-selected" "$c/started-persistent" && printf same || printf changed)" same "$app/$variant inherited raw consumer and persistent inputs"
    check "$(tail -n 4 "$c/started-consumer")" "$(cat "$c/config-observed")" "$app/$variant controlled executable reads published runtime/config"
    check "$(cat "$c/fresh-events")" $'repository\npackages\nversion\nraw\nfrontend\nruntime\nmarker\npassword\ntoken\nconfig\nreload\ninflux-start\nscrutiny-start' "$app/$variant ordered prerequisites and publication before service"
    check "$(cat "$c/repositories")" 'influxdb https://repos.influxdata.com/influxdb2.key https://repos.influxdata.com/debian stable main' "$app/$variant existing repository contract"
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
    check "$(grep -c 'Scrutiny runtime stage retained at' "$c/output" || true)" 1 "$app/$variant retained stage reported"
  else
    check "$(find "$c/tmp" -maxdepth 1 -name 'scrutiny-runtime.*' | wc -l)" 0 "$app/$variant runtime stage retired"
  fi
  check "$(find "$c/home" "$c/opt/scrutiny/config" -maxdepth 1 \( -name '.scrutiny-marker.*' -o -name '.scrutiny.yaml.*' \) | wc -l)" 0 "$app/$variant owned publication files retired"
  if [[ "$release_scenario" == yaml-retry && "$rc" == 0 ]]; then scrutiny_fresh_retry_assert; fi
  scrutiny_fresh_privacy_assert
}

runtime_hooks_assert() {
  if [[ "$role" == update ]]; then
    scrutiny_base_runtime_hooks_assert
  else
    scrutiny_fresh_assert
  fi
}

release_executable_variants
for architecture in amd64 arm64; do
  for scenario in repository package version-query version-old version-empty raw-empty frontend-transport frontend-partial frontend-corrupt frontend-missing frontend-empty frontend-link frontend-wrong-tag runtime-link runtime-publish marker marker-copy marker-empty password password-malformed token token-malformed config-write config-mode config-publish config-nonregular service-reload service-influx service-scrutiny cleanup cleanup-transport trace yaml-retry; do
    variants+=("$architecture:install:$scenario")
  done
done
runtime_hooks_main "$@"
