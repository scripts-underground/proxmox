#!/usr/bin/env bash
# Original menu hooks, cold pending retry, native archives and final executable.
# shellcheck disable=SC2034,SC2154
script_type=lxc
variants=(hacs hacs-transfer hacs-partial hacs-empty hacs-interpreter filebrowser)
if [[ "$app" == podman-homeassistant ]]; then
  variants+=(filebrowser-transfer filebrowser-partial filebrowser-empty filebrowser-interpreter)
else
  variants+=(filebrowser-download filebrowser-archive filebrowser-member filebrowser-publish)
fi
runtime_hooks_variant() {
  choice=${variant%%-*}
  [[ "$variant" == "$choice" ]] || fault=${variant#*-}
}
runtime_hooks_model() {
  export INSTALL_LOG="$BUILD_LOG"
  : > "$INSTALL_LOG"
  msg_info() { :; }
  msg_ok() { printf 'ok %s\n' "$*"; }
  msg_warn() { :; }
  msg_error() { printf 'error %s\n' "$*" >&2; }
  apt() { :; }
  msg_menu() {
    local selection=3
    [[ "$(cat "$c/choice")" != filebrowser ]] || selection=4
    [[ "$APP_CASE" != podman-homeassistant ]] || selection=$((selection - 1))
    printf '%s\n' "$selection"
  }
  curl() {
    local url=${!#} out='' format=''
    case "$url" in
      https://get.hacs.xyz | https://raw.githubusercontent.com/filebrowser/get/master/get.sh)
        [[ $# == 4 && "$1" == -fsSL && "$2" == -o ]] || return 91
        printf '%s\n' "$url" >> "$c/requests"
        [[ "$APP_FAULT" != transfer ]] || return 17
        if [[ "$APP_FAULT" == empty ]]; then
          : > "$3"
          return 0
        fi
        command cp -- "$c/installer" "$3" || return $?
        [[ "$APP_FAULT" != partial ]] || return 17
        ;;
      https://api.github.com/repos/filebrowser/filebrowser/releases/latest)
        # This display-only request must not choose the pinned asset.
        printf '{"tag_name": "v99.0.0"}\n'
        ;;
      https://api.github.com/repos/filebrowser/filebrowser/releases/tags/v2.23.0)
        printf '%s\n' "$url" >> "$c/metadata-requests"
        while (($#)); do
          case "$1" in -o)
            out=$2
            shift
            ;;
          -w)
            format=$2
            shift
            ;;
          esac
          shift
        done
        [[ -n "$out" && "$format" == '%{http_code}' ]] || return 92
        command cp -- "$c/release.json" "$out" || return $?
        printf 200
        ;;
      *) return 93 ;;
    esac
  }
  curl_download() {
    [[ $# == 2 && "$2" == https://fixture.invalid/v2.23.0/linux-amd64-filebrowser.tar.gz ]] || return 94
    printf '%s\n' "$2" >> "$c/requests"
    command cp -- "$c/release.tar.gz" "$1" || return $?
    [[ "$APP_FAULT" != download ]] || return 17
    if [[ "$APP_FAULT" == archive ]]; then printf 'invalid archive\n' > "$1"; fi
    if [[ "$APP_FAULT" == member ]]; then command cp -- "$c/missing-member.tar.gz" "$1"; fi
    return 0
  }
  mv() {
    if [[ "$APP_FAULT" == publish && "${!#}" == /usr/local/bin/filebrowser ]]; then return 42; fi
    command mv "$@"
  }
  systemctl() {
    printf '%s\n' "$*" >> "$c/services"
    [[ "$*" == *--now* && "${!#}" == filebrowser ]] || return 95
    local exec_start
    local -a argv=()
    exec_start=$(sed -n 's/^ExecStart=//p' "$c/etc/systemd/system/filebrowser.service")
    read -r -a argv <<< "$exec_start"
    [[ ${#argv[@]} == 3 && "${argv[0]}" == /usr/local/bin/filebrowser ]] || return 96
    "${argv[@]}"
  }
}
runtime_hooks_setup() {
  mkdir -p "$c/hass" "$c/archive" "$c/etc/containers/systemd"
  : > "$c/etc/containers/systemd/homeassistant.container"
  printf '%s\n' "$choice" > "$c/choice"
  printf 'old HACS bytes\n' > "$c/hass/integration"
  printf 'operator configuration\n' > "$c/hass/configuration.yaml"
  : > "$c/requests"
  : > "$c/metadata-requests"
  cp "$ROOT/tests/lib/runtime-hooks/filebrowser-consumer.py" "$c/archive/filebrowser"
  chmod 0755 "$c/archive/filebrowser"
  tar -czf "$c/release.tar.gz" -C "$c/archive" filebrowser
  printf unrelated > "$c/archive/unrelated"
  tar -czf "$c/missing-member.tar.gz" -C "$c/archive" unrelated
  printf '%s\n' '{"tag_name":"v2.23.0","assets":[{"browser_download_url":"https://fixture.invalid/v99.0.0/linux-arm64-filebrowser.tar.gz"},{"browser_download_url":"https://fixture.invalid/v2.23.0/linux-amd64-filebrowser.tar.gz"}]}' > "$c/release.json"
  cat > "$c/installer" << 'INSTALLER'
#!/bin/bash
set -euo pipefail
# SOURCE_BYTES_MUST_NOT_BE_LOGGED
cmp -- "$0" "$APP_FIXTURE/installer"
printf '%s\n' "$#" > "$APP_FIXTURE/argc"
printf '%s\n' "$PWD" > "$APP_FIXTURE/installer-cwd"
[[ "$APP_FAULT" != interpreter ]] || exit 43
if [[ "$(cat "$APP_FIXTURE/choice")" == hacs ]]; then
  printf 'new HACS bytes\n' > ./integration
else
  install -m 755 -- "$APP_FIXTURE/archive/filebrowser" /usr/local/bin/filebrowser
fi
printf 'native-installer-stdout\n'
printf 'native-installer-stderr\n' >&2
INSTALLER
}
runtime_hooks_expected() {
  case "$fault" in
    transfer | partial) expected=17 ;;
    empty) expected=65 ;;
    interpreter) expected=43 ;;
    download) expected=250 ;;
    archive) expected=251 ;;
    member) expected=252 ;;
    publish) expected=42 ;;
  esac
}
homeassistant_consumer_assert() {
  if [[ "$choice" == hacs ]]; then
    check "$(cat "$c/hass/integration")" 'new HACS bytes' "$app/$variant HACS concrete cwd consumer"
    check "$(cat "$c/installer-cwd")" "$c/hass" "$app/$variant original HACS working directory"
  else
    local consumer_status=0
    python3 - "$c" "$app" << 'PY' || consumer_status=$?
import json, pathlib, sys
c = pathlib.Path(sys.argv[1])
password = 'community-scripts.org' if sys.argv[2] == 'podman-homeassistant' else 'scripts-underground.org'
expected = {'address': '0.0.0.0', 'users': {'admin': {'password': password, 'admin': True}}}
assert json.loads((c/'service-consumer.json').read_text()) == expected
assert json.loads((c/'filebrowser.json').read_text()) == expected
calls = [json.loads(line) for line in (c/'filebrowser-calls').read_text().splitlines()]
assert [row['args'] for row in calls] == [
    ['config', 'init', '-a', '0.0.0.0'], ['config', 'set', '-a', '0.0.0.0'],
    ['users', 'add', 'admin', password, '--perm.admin'], ['-r', '/']]
assert all(row['executable'] == '/usr/local/bin/filebrowser' for row in calls)
assert (c/'local/bin/filebrowser').read_bytes() == (c/'archive/filebrowser').read_bytes()
assert (c/'local/bin/filebrowser').stat().st_mode & 0o777 == 0o755
PY
    check "$consumer_status" 0 "$app/$variant published executable consumes final config at service start"
    if [[ "$app" == homeassistant ]]; then
      check "$(cat "$c/home/.filebrowser")" 2.23.0 "$app/$variant pinned publication marker"
      check "$(sort -u "$c/metadata-requests")" https://api.github.com/repos/filebrowser/filebrowser/releases/tags/v2.23.0 "$app/$variant actual release owner selects exact pin"
    fi
  fi
}
runtime_hooks_assert() {
  homeassistant_requests_assert 1
  check "$(cat "$c/hass/configuration.yaml")" 'operator configuration' "$app/$variant keeps HA configuration"
  if [[ "$expected" == 0 ]]; then
    homeassistant_consumer_assert
  else
    check "$(cat "$c/hass/integration")" 'old HACS bytes' "$app/$variant no failed HACS publication"
    local path
    for path in local/bin/filebrowser filebrowser-calls filebrowser.json service-consumer.json home/.filebrowser; do
      check "$(test -e "$c/$path" && printf present || printf absent)" absent "$app/$variant failure before $path"
    done
  fi
  if [[ "$choice" == hacs || "$app" == podman-homeassistant ]]; then
    case "$fault" in
      transfer | partial | empty) check "$(test -f "$c/argc" && printf ran || printf absent)" absent "$app/$variant transfer failure before interpreter" ;;
      *) check "$(cat "$c/argc")" 0 "$app/$variant literal no-argument invocation" ;;
    esac
    if [[ "$expected" == 0 ]]; then homeassistant_output_assert "$c/output" "$c/build.log"; fi
  fi
  check "$(grep -l 'SOURCE_BYTES_MUST_NOT_BE_LOGGED' "$c/output" "$c/build.log" | wc -l)" 0 "$app/$variant source never becomes logging output"
  sha256sum "$c/local/sbin/update" > "$c/frozen-before"
}
homeassistant_output_assert() {
  local destination=$1 other=$2 token
  if [[ "$mode" == no ]]; then destination=$2 other=$1; fi
  for token in native-installer-stdout native-installer-stderr; do
    check "$(grep -Fxc "$token" "$destination" || true)" 1 "$app/$variant native output follows STD"
    check "$(grep -Fxc "$token" "$other" || true)" 0 "$app/$variant native output not duplicated"
  done
}
homeassistant_requests_assert() {
  local expected_url=https://get.hacs.xyz
  if [[ "$choice" == filebrowser ]]; then
    expected_url=https://raw.githubusercontent.com/filebrowser/get/master/get.sh
    if [[ "$app" == homeassistant ]]; then
      expected_url=https://fixture.invalid/v2.23.0/linux-amd64-filebrowser.tar.gz
    fi
  fi
  check "$(wc -l < "$c/requests")" "$1" "$app/$variant exact transfer count"
  check "$(sort -u "$c/requests")" "$expected_url" "$app/$variant original selected installer or pinned asset URL"
}
runtime_hooks_retry_assert() {
  homeassistant_consumer_assert
  homeassistant_requests_assert 2
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/frozen-before")" "$app/$variant same frozen updater retries"
  if [[ "$choice" == hacs || "$app" == podman-homeassistant ]]; then
    check "$(cat "$c/argc")" 0 "$app/$variant retry preserves no arguments"
    homeassistant_output_assert "$c/retry-output" "$c/retry.log"
  fi
}
