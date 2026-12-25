#!/usr/bin/env bash
# Actual bundle, architecture, release and pending owners; external effects only.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/harness.sh"
app=github-runner
script_type=lxc
variants=(install-amd64 install-arm64 install-uname-amd64 install-uname-arm64 update-amd64 update-arm64 update-uname-amd64 update-uname-arm64 install-arch-error update-arch-error)
hook_paths=()

runtime_hooks_variant() {
  case "$variant" in install-*) role=install ;; esac
  case "$variant" in *-arch-error) fault='arch-error' ;; esac
}
runtime_hooks_model() {
  apt() { printf '%s\n' "$*" >> "$c/packages"; }
  setup_nodejs() { :; }
  useradd() { printf '%s\n' "$*" >> "$c/users"; }
  dpkg() {
    [[ "$1" == --print-architecture ]] || return 64
    printf 'dpkg\n' >> "$c/architecture-calls"
    [[ "$APP_FAULT" != arch-error ]] || return 43
    [[ ! -f "$c/use-uname" ]] || return 1
    cat "$c/receiver-arch"
  }
  uname() {
    [[ "$1" == -m ]] || {
      command uname "$@"
      return
    }
    printf 'uname\n' >> "$c/architecture-calls"
    [[ "$APP_FAULT" != arch-error ]] || return 43
    case "$(cat "$c/receiver-arch")" in amd64) printf 'x86_64\n' ;; arm64) printf 'aarch64\n' ;; esac
  }
  curl() {
    local out='' format='' url='' body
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
    printf '%s\n' "$url" >> "$c/requests"
    [[ "$url" == https://api.github.com/repos/actions/runner/releases/* ]] || return 64
    body='{"tag_name":"v2.0.0","assets":[{"name":"actions-runner-linux-x64-2.0.0.tar.gz","browser_download_url":"https://fixture.invalid/actions-runner-linux-x64-2.0.0.tar.gz"},{"name":"actions-runner-linux-arm64-2.0.0.tar.gz","browser_download_url":"https://fixture.invalid/actions-runner-linux-arm64-2.0.0.tar.gz"}]}'
    [[ "$url" != *'?'* ]] || body="[$body]"
    if [[ -n "$out" ]]; then printf '%s' "$body" > "$out"; else printf '%s' "$body"; fi
    [[ -z "$format" ]] || printf 200
  }
  curl_download() {
    printf '%s\n' "$2" >> "$c/downloads"
    case "$2" in
      https://fixture.invalid/actions-runner-linux-x64-2.0.0.tar.gz) tar -czf "$1" -C "$c/payload-x64" . ;;
      https://fixture.invalid/actions-runner-linux-arm64-2.0.0.tar.gz) tar -czf "$1" -C "$c/payload-arm64" . ;;
      *) return 64 ;;
    esac
  }
  systemctl() {
    printf '%s\n' "$*" >> "$c/services"
    if [[ "$*" == 'start actions-runner' ]]; then /opt/actions-runner/run.sh > "$c/started-consumer"; fi
  }
}
runtime_hooks_setup() {
  local arch=amd64 alias source_arch=aarch64 file
  case "$variant" in *arm64) arch=arm64 source_arch=x86_64 ;; esac
  printf '%s\n' "$arch" > "$c/receiver-arch"
  case "$variant" in *-uname-*) : > "$c/use-uname" ;; esac
  for file in requests downloads architecture-calls source-arch-calls packages users; do : > "$c/$file"; done
  # The creator has the opposite architecture. Source declarations must not ask it.
  printf 'uname() { printf "queried\\n" >> %q; printf "%%s\\n" %q; }\n' "$c/source-arch-calls" "$source_arch" > "$c/context.sh"
  for alias in x64 arm64; do
    mkdir -p "$c/payload-$alias"
    printf '#!/bin/sh\nprintf "runner-%s\\n"\n' "$alias" > "$c/payload-$alias/run.sh"
    chmod 0755 "$c/payload-$alias/run.sh"
  done
  if [[ "$role" == update ]]; then
    mkdir -p "$c/opt/actions-runner"
    printf '#!/bin/sh\nprintf "old-runner\\n"\n' > "$c/opt/actions-runner/run.sh"
    chmod 0755 "$c/opt/actions-runner/run.sh"
    printf '1.0.0\n' > "$c/home/.actions-runner"
    for file in .runner .credentials .credentials_rsaparams .env .path; do
      printf 'operator %s\n' "$file" > "$c/opt/actions-runner/$file"
    done
    cat > "$c/etc/systemd/system/actions-runner.service" << 'UNIT'
[Service]
User=runner
WorkingDirectory=/opt/actions-runner
ExecStart=/opt/actions-runner/run.sh
Environment=OPERATOR_SETTING=retained
UNIT
    cp "$c/etc/systemd/system/actions-runner.service" "$c/expected-unit"
  fi
}
runtime_hooks_expected() { [[ "$fault" != arch-error ]] || expected=43; }
runtime_hooks_assert() {
  local alias=x64 file
  [[ "$(cat "$c/receiver-arch")" != arm64 ]] || alias=arm64
  check "$(stat -c %s "$c/source-arch-calls")" 0 "$app/$variant source extraction never resolves creator architecture"
  check "$(grep -c RUNNER_ARCH "$c/hooks.sh" || true)" 0 "$app/$variant serialized hooks have no source-only dependency"
  check "$(grep -c '^dpkg$' "$c/architecture-calls" || true)" 1 "$app/$variant actual architecture helper queries receiving dpkg"
  if [[ -f "$c/use-uname" || "$fault" == arch-error ]]; then
    check "$(grep -c '^uname$' "$c/architecture-calls" || true)" 1 "$app/$variant actual architecture helper uses receiving fallback"
  fi
  if [[ "$fault" == arch-error ]]; then
    check "$(stat -c %s "$c/services")" 0 "$app/$variant architecture failure precedes service effects"
    check "$(stat -c %s "$c/requests")" 0 "$app/$variant architecture failure precedes release selection"
    check "$(stat -c %s "$c/downloads")" 0 "$app/$variant architecture failure precedes deployment"
    if [[ "$role" == update ]]; then
      check "$("$c/opt/actions-runner/run.sh")" old-runner "$app/$variant failed architecture retains old executable"
      check "$(cat "$c/home/.actions-runner")" 1.0.0 "$app/$variant failed architecture retains old marker"
    fi
  elif [[ "$rc" == 0 ]]; then
    check "$(cat "$c/downloads")" "https://fixture.invalid/actions-runner-linux-$alias-2.0.0.tar.gz" "$app/$variant receiving architecture selects actual archive"
    check "$("$c/opt/actions-runner/run.sh")" "runner-$alias" "$app/$variant deployed executable consumes selected bytes"
    check "$(cat "$c/home/.actions-runner")" 2.0.0 "$app/$variant release owner publishes matching marker"
    check "$(grep -E '^(User|WorkingDirectory|ExecStart)=' "$c/etc/systemd/system/actions-runner.service")" $'User=runner\nWorkingDirectory=/opt/actions-runner\nExecStart=/opt/actions-runner/run.sh' "$app/$variant unit retains runner account and executable path"
    if [[ "$role" == update ]]; then
      check "$(cat "$c/started-consumer")" "runner-$alias" "$app/$variant service consumes receiving-architecture executable"
    else
      check "$(cat "$c/users")" '-m -s /bin/bash runner' "$app/$variant install retains runner account recipe"
      check "$(cat "$c/services")" 'enable -q actions-runner' "$app/$variant fresh runner is enabled without premature start"
    fi
  fi
  if [[ "$role" == update ]]; then
    check "$(cmp -s "$c/expected-unit" "$c/etc/systemd/system/actions-runner.service" && printf same || printf changed)" same "$app/$variant existing unit retained"
    for file in .runner .credentials .credentials_rsaparams .env .path; do
      check "$(cat "$c/opt/actions-runner/$file")" "operator $file" "$app/$variant retains configuration $file"
    done
  fi
}
# An architecture refusal has no productive state to retry. Both roles exercise it.
runtime_hooks_retry_needed() { return 1; }
runtime_hooks_main "$@"
