#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154 # App callbacks are invoked by the harness.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/harness.sh"
app=tubearchivist
script_type=lxc
variants=(fresh update current lookup download build runtime start beat)
hook_paths=(/youtube youtube /cache cache-alias)

runtime_hooks_model() {
  if [[ "$APP_ROLE" == update && ! -e "$c/initial-units" ]]; then
    (
      source "$c/hooks.sh"
      source /dev/stdin <<< "$var_lxc_ta_recipe"
      local ta_root=/opt/tubearchivist ta_backend=/opt/tubearchivist/backend ta_env=/opt/tubearchivist/.env unit
      for unit in tubearchivist tubearchivist-celery tubearchivist-beat; do
        ta_render_unit "$unit" > "$c/etc/systemd/system/$unit.service" || exit "$?"
      done
    ) || return "$?"
    : > "$c/initial-units"
  fi
  apt() { printf '%s\n' "$*" >> "$c/packages"; }
  setup_deb822_repo() { printf '%s\n' "$1" >> "$c/repos"; }
  install() {
    if [[ "$1 $2" == '-d -o' ]]; then
      shift
      shift 4
      command install -d -- "$@"
    else command install "$@"; fi
  }
  sysctl() { :; }
  setup_uv() {
    [[ "$APP_FAULT" != runtime ]] || return 51
    printf '%s\n' "${PYTHON_VERSION:-unset}" > "$c/python-series"
  }
  setup_nodejs() { printf '%s\n' "$NODE_VERSION" > "$c/node-series"; }
  uv() {
    case "$1" in
      venv) [[ "$2 $3 $4" == '--clear --python 3.14' ]] && mkdir -p "$5/bin" ;;
      pip) [[ "$*" == *'/backend/requirements.txt celery[redis]' ]] ;;
      *) return 65 ;;
    esac
  }
  npm() {
    printf '%s %s\n' "${PWD##*/}" "$*" >> "$c/npm"
    [[ "$APP_FAULT" != build ]] || return 52
    if [[ "$*" == 'run build:deploy' ]]; then
      mkdir -p dist
      printf '<html>selected asset</html>\n' > dist/index.html
    fi
  }
  systemctl() {
    printf '%s\n' "$*" >> "$c/services"
    if [[ "$1" == show ]]; then
      if [[ "${!#}" == --property=ActiveState,MainPID ]]; then
        printf 'ActiveState=active\nMainPID=12345\n'
      elif [[ -f "$c/etc/systemd/system/$2.service" ]]; then
        printf 'LoadState=loaded\nFragmentPath=%s/etc/systemd/system/%s.service\nDropInPaths=\n' "$c" "$2"
      else
        printf 'LoadState=not-found\nFragmentPath=\nDropInPaths=\n'
      fi
    elif [[ "$1 ${2:-}" == 'start ta-bgutil' && "$APP_FAULT" == start ]]; then
      return 57
    elif [[ "$1 ${2:-}" == 'start ta-bgutil' ]]; then
      : > "$c/provider-started"
    elif [[ "$1 ${2:-}" == 'stop ta-bgutil' ]]; then
      rm -f -- "$c/provider-started"
    elif [[ "$1 ${2:-}" == 'start tubearchivist-beat' && "$APP_FAULT" == beat ]]; then
      grep -qx 'Type=notify' "$c/etc/systemd/system/tubearchivist-beat.service" || return 0
      return 58
    fi
  }
  ss() {
    if [[ "${!#}" == 'sport = :4416' && -e "$c/provider-started" ]]; then
      printf 'LISTEN 0 511 127.0.0.1:4416 0.0.0.0:* users:(("node",pid=12345,fd=20))\n'
    fi
  }
  systemd-run() {
    # Native parser coverage belongs to the maintenance test; here only the
    # service/management execution is modeled, not data replacement or release.
    if [[ "$*" == *'print(json.dumps('* ]]; then
      if [[ "$APP_ROLE" == install ]]; then
        printf '{"port":"80","private":"","paths":{}}\n'
      else
        printf '{"port":"8123","private":"","paths":{"TA_CACHE_DIR":"%s/opt/tubearchivist/cache with spaces","TA_MEDIA_DIR":"%s/opt/tubearchivist/media"}}\n' "$c" "$c"
      fi
    elif [[ "$*" == *'--json ping'* ]]; then
      printf '{"celery@%s":{"ok":"pong"}}\n' "$(hostname)"
    else
      printf '%s\n' "$*" >> "$c/management"
    fi
  }
  curl() {
    local output='' format='' url='' tag body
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
        http://* | https://*) url=$1 ;;
      esac
      shift
    done
    case "$url" in
      */api/health/)
        [[ "$url" == http://127.0.0.1:80/* || "$url" == http://127.0.0.1:8123/* ]] || return 22
        body='"OK"'
        ;;
      */_cluster/health) body='{}' ;;
      */4416/ping | *:4416/ping) body='{"version":"2.0.2"}' ;;
      *)
        [[ "$APP_FAULT" != lookup ]] || return 28
        tag=v0.6.0
        case "$url" in */tags/*) tag=${url##*/} ;; */denoland/*) tag=v2.9.5 ;; esac
        if [[ "$url" == */denoland/* ]]; then
          body="{\"tag_name\":\"$tag\",\"assets\":[{\"browser_download_url\":\"https://fixture.invalid/deno-$(uname -m)-unknown-linux-gnu.zip\"}]}"
        else
          body="{\"tag_name\":\"$tag\",\"assets\":[]}"
        fi
        ;;
    esac
    if [[ -n "$output" ]]; then printf '%s' "$body" > "$output"; else printf '%s' "$body"; fi
    [[ -z "$format" ]] || printf 200
  }
  curl_download() {
    if [[ "$2" == *.zip ]]; then
      /usr/bin/python3 -B -c 'import sys, zipfile; z = zipfile.ZipFile(sys.argv[1], "w"); z.writestr("deno", "fixture deno"); z.close()' "$1"
      return "$?"
    fi
    [[ "$APP_FAULT" != download ]] || return 22
    if [[ "$2" == *bgutil* ]]; then
      tar -czf "$1" -C "$c" provider
    else
      tar -czf "$1" -C "$c" payload
    fi
  }
}

runtime_hooks_variant() {
  case "$variant" in lookup | start | beat) fault=$variant ;; esac
}

runtime_hooks_expected() {
  case "$fault" in lookup) expected=28 ;; start) expected=57 ;; beat) expected=58 ;; esac
}

runtime_hooks_setup() {
  mkdir -p "$c/etc/elasticsearch/jvm.options.d" "$c/var/lib/elasticsearch" \
    "$c/payload/"{backend/config/management/commands,frontend,docker_assets} "$c/provider/server/node_modules/.bin"
  : > "$c/payload/backend/config/management/commands/ta_stop_on_error.py"
  : > "$c/payload/backend/requirements.txt"
  : > "$c/payload/frontend/package-lock.json"
  : > "$c/payload/docker_assets/backend_start.py"
  cat > "$c/provider/server/node_modules/.bin/tsc" << 'SH'
#!/bin/bash
mkdir -p build
printf 'provider\n' > build/main.js
SH
  chmod 0755 "$c/provider/server/node_modules/.bin/tsc"
  printf '2.9.5\n' > "$c/home/.deno"
  hook_paths=(/youtube youtube /cache cache-alias /var/lib/elasticsearch var/lib/elasticsearch)
  if [[ "$role" == update ]]; then
    mkdir -p "$c/opt/$app/"{backend,media,'cache with spaces'}
    ln -s ../.env "$c/opt/$app/backend/.env"
    ln -s "/opt/$app/media" "$c/youtube"
    printf 'existing SQLite sidecar\n' > "$c/opt/$app/cache with spaces/db.sqlite3-wal"
    printf 'existing media bytes\n' > "$c/opt/$app/media/video.mp4"
    stat -c '%i %a %u %g' "$c/opt/$app/media/video.mp4" > "$c/before-stat"
    if [[ "$variant" == current ]]; then
      printf '0.6.0\n' > "$c/home/.$app"
      cp "$c/home/.$app" "$c/home/.$app-native-v1"
    fi
    [[ "$variant" != update ]] || printf '0.6.0\n' > "$c/home/.$app"
  fi
}

runtime_hooks_failure_services_assert() {
  if [[ "$fault" == beat ]]; then
    check "$(grep -c '^start tubearchivist-beat$' "$c/services" || true)" 1 "$app/$variant reaches the checked beat start"
    check "$(grep -c 'Tube Archivist is ready' "$c/output" "$c/build.log" 2> /dev/null | grep -Ec ':[1-9][0-9]*$' || true)" 0 "$app/$variant no readiness success before the beat start job succeeds"
    check "$(test -e "$c/home/.$app-native-v1" && printf present || printf absent)" absent "$app/$variant failed beat does not certify source activation"
  else
    check "$(grep -Ec '^start tubearchivist( |$)' "$c/services" || true)" 0 "$app/$variant failure never starts the web service"
  fi
}

runtime_hooks_assert() {
  runtime_hooks_configuration_assert
  if [[ "$role" == install ]]; then
    # The cold fixture already has system Python. The normal runtime package
    # transaction retains it; there must be no separate bootstrap transaction.
    check "$(grep -Ec '(^| )python3( |$)' "$c/packages" || true)" 1 "$app/$variant needs no separate system Python bootstrap"
  fi
  if [[ "$role" == update ]]; then
    check "$(cat "$c/opt/$app/cache with spaces/db.sqlite3-wal")" 'existing SQLite sidecar' "$app/$variant retains whole configured cache"
    check "$(stat -c '%i %a %u %g' "$c/opt/$app/media/video.mp4")" "$(cat "$c/before-stat")" "$app/$variant retains media inode/mode/owner"
    check "$(readlink "$c/opt/$app/backend/.env")" ../.env "$app/$variant retains backend environment alias"
    check "$(cat "$c/repos" 2> /dev/null || true)" '' "$app/$variant does not reprovision Elastic"
  fi
  if [[ "$variant" == current || "$variant" == lookup ]]; then
    check "$(cat "$c/services")" '' "$app/$variant no service work without a selected update"
  elif [[ "$rc" == 0 ]]; then
    check "$(cat "$c/python-series" 2> /dev/null || true)" 3.14 "$app/$variant selected Python3.14"
    check "$(cat "$c/node-series" 2> /dev/null || true)" 24 "$app/$variant selected Node24"
    check "$(cat "$c/opt/$app/backend/static/index.html" 2> /dev/null || true)" '<html>selected asset</html>' "$app/$variant serves selected frontend build"
    check "$(cat "$c/home/.ta-bgutil" 2> /dev/null || true)" 2.0.2 "$app/$variant selected exact provider release"
  fi
}

runtime_hooks_retry_assert() {
  if [[ "$retry" != 0 ]]; then grep -E 'exit code|Deno|deno|failed' "$c/retry-output" | tail -5 || :; fi
  check "$(cat "$c/opt/$app/cache with spaces/db.sqlite3-wal")" 'existing SQLite sidecar' "$app/$variant retry retains configured cache"
  check "$(cat "$c/opt/$app/media/video.mp4")" 'existing media bytes' "$app/$variant retry retains media"
  check "$(cat "$c/opt/$app/backend/static/index.html" 2> /dev/null || true)" '<html>selected asset</html>' "$app/$variant retry reaches rebuilt frontend"
  check "$(cat "$c/home/.$app-native-v1" 2> /dev/null || true)" 0.6.0 "$app/$variant retry certifies the activated version"
}

runtime_hooks_main "$@"
