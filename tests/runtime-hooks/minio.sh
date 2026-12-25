#!/usr/bin/env bash
# Baked version consumed by real cold install/update; only external effects modeled.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/harness.sh"
app=minio
script_type=lxc
variants=(fresh explicit decline decline-explicit)
hook_paths=(/data data /home/minio-user minio-home)

runtime_hooks_variant() {
  case "$variant" in fresh | explicit) role=install ;; esac
}
runtime_hooks_model() {
  apt-get() { printf '%s\n' "$*" >> "$c/packages"; }
  useradd() { printf '%s\n' "$*" >> "$c/users"; }
  openssl() { printf 'fixtureAlphanumericEntropy1234567890\n'; }
  curl() {
    local url='' out=''
    while (($#)); do
      case "$1" in
        -o)
          out=$2
          shift
          ;;
        https:*) url=$1 ;;
      esac
      shift
    done
    printf '%s\n' "$url" >> "$c/requests"
    case "$url" in
      https://api.github.com/repos/minio/minio/releases/latest)
        printf '{"tag_name":"RELEASE.2025-09-07T16-13-09Z"}\n'
        ;;
      https://dl.min.io/server/minio/release/linux-amd64/archive/minio.RELEASE.*)
        [[ "$out" == /usr/local/bin/minio ]] || return 64
        printf '%s\n' "$url" >> "$c/downloads"
        printf '#!/bin/sh\nprintf "%%s\\n" %q\nprintf "%%s\\n" "$@"\n' "${url##*minio.RELEASE.}" > "$out"
        ;;
      *) return 64 ;;
    esac
  }
  systemctl() {
    printf '%s\n' "$*" >> "$c/services"
    if [[ "$*" == 'enable -q --now minio' ]]; then
      # Execute the fixture payload through the generated unit's actual argv.
      python3 - "$c" << 'PY'
import configparser, pathlib, shlex, subprocess, sys
c = pathlib.Path(sys.argv[1])
unit = configparser.ConfigParser(interpolation=None)
unit.read(c / 'etc/systemd/system/minio.service')
result = subprocess.run(shlex.split(unit['Service']['ExecStart']), check=True, capture_output=True)
(c / 'started-consumer').write_bytes(result.stdout)
PY
    fi
  }
}
runtime_hooks_setup() {
  local selected=2025-04-22T22-12-26Z file
  mkdir -p "$c/etc/default"
  for file in requests downloads packages users; do : > "$c/$file"; done
  : > "$c/context.sh"
  case "$variant" in
    explicit | decline-explicit)
      selected=2025-04-18T19-09-19Z
      printf 'var_lxc_feature_rich_version=%q\n' "$selected" > "$c/context.sh"
      ;;
  esac
  printf '%s\n' "$selected" > "$c/expected-version"
  if [[ "$role" == update ]]; then
    printf '#!/bin/sh\nprintf "old-minio\\n"\n' > "$c/local/bin/minio"
    chmod 0755 "$c/local/bin/minio"
    cp "$c/local/bin/minio" "$c/expected-executable"
    printf '%s\n' "$selected" > "$c/opt/minio_version.txt"
    printf 'n\n' > "$c/stdin"
  fi
}
runtime_hooks_assert() {
  local selected
  selected=$(cat "$c/expected-version")
  check "$(grep -c FEATURE_RICH_VERSION "$c/hooks.sh" || true)" 0 "$app/$variant no untransported feature version dependency"
  check "$(cat "$c/opt/minio_version.txt" 2> /dev/null || true)" "$selected" "$app/$variant installed marker uses the selected baked version"
  if [[ "$role" == install && "$rc" == 0 ]]; then
    check "$(cat "$c/downloads")" "https://dl.min.io/server/minio/release/linux-amd64/archive/minio.RELEASE.$selected" "$app/$variant exact selected archive downloaded"
    check "$("$c/local/bin/minio")" "$selected" "$app/$variant selected version reaches executable consumer"
    check "$(cat "$c/started-consumer")" "$selected"$'\nserver\n--console-address\n:9001\n'"$c/data" "$app/$variant generated unit consumes selected executable and mapped data directory"
    # The harness leaves the unit's optional-path '-' prefix literal. The service
    # model executes only ExecStart; it never reads the VM's real /etc/default.
    check "$(grep '^EnvironmentFile=' "$c/etc/systemd/system/minio.service")" 'EnvironmentFile=-/etc/default/minio' "$app/$variant unit retains its production credentials path"
    check "$(grep '^MINIO_ROOT_USER=' "$c/etc/default/minio")" MINIO_ROOT_USER=minioadmin "$app/$variant credentials are written only to the mapped path"
    check "$(test -d "$c/data" && test -d "$c/minio-home" && printf present || printf missing)" present "$app/$variant app-specific writes remain mapped"
  elif [[ "$role" == update ]]; then
    check "$(grep -Fc "You are currently running the last feature-rich community version: $selected" "$c/output" || true)" 1 "$app/$variant warning consumes the same baked version"
    check "$(grep -Fc 'No update performed.' "$c/output" || true)" 1 "$app/$variant explicit decline acknowledged"
    check "$(cmp -s "$c/local/bin/minio" "$c/expected-executable" && printf same || printf changed)" same "$app/$variant explicit decline preserves exact executable bytes"
    check "$(cat "$c/requests")" https://api.github.com/repos/minio/minio/releases/latest "$app/$variant decline performs only release metadata request"
    check "$(stat -c %s "$c/downloads")" 0 "$app/$variant decline never downloads an executable"
    check "$(stat -c %s "$c/services")" 0 "$app/$variant decline never stops or starts a service"
    check "$(test -e "$c/local/bin/minio_bak" && printf present || printf absent)" absent "$app/$variant decline never moves the installed executable"
  fi
}
runtime_hooks_retry_needed() { return 1; }
runtime_hooks_main "$@"
