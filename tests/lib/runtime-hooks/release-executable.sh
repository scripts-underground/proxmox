#!/usr/bin/env bash
# Cold install/update publication fixtures. Members own app names, asset spelling,
# paths and persistent inputs; selectors, bundle and publication owners stay real.
# shellcheck disable=SC2034,SC2154
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
script_type=lxc
hook_paths=()

release_executable_variants() {
  local architecture operation scenario
  variants=()
  for architecture in amd64 arm64; do
    for operation in install update; do
      # An unpinned cold process follows the pinned one to detect input leakage.
      for scenario in pinned selected transport partial publish-binary arch-failure unsupported; do
        variants+=("$architecture:$operation:$scenario")
      done
      if [[ "$release_format" == archive ]]; then
        for scenario in missing wrong-member member-empty member-link corrupt publish-marker; do
          variants+=("$architecture:$operation:$scenario")
        done
      fi
      if [[ "${release_resolves_identity:-0}" == 1 ]]; then
        variants+=("$architecture:$operation:version-producer")
      fi
    done
    for scenario in no-update checker-one checker22 malformed pending-same; do
      variants+=("$architecture:update:$scenario")
    done
  done
}

runtime_hooks_variant() {
  IFS=: read -r release_arch role release_scenario <<< "$variant"
  case "$release_scenario" in
    pinned | selected | no-update | pending-same) fault=none ;;
    *) fault=$release_scenario ;;
  esac
}

release_executable_path() {
  printf '%s/%s\n' "$release_root" "$release_member"
}

release_executable_write() {
  local destination=$1 tag=$2 architecture=$3 path
  cat > "$destination" << 'EXECUTABLE'
#!/usr/bin/env bash
set -euo pipefail
# Controlled consumer, not the upstream application's runtime/config parser.
release_fixture_consume() {
  local identity=$1 root=$2 path
  shift 2
  printf '%s\n' "$identity"
  for path in "$@"; do
    printf 'READ %s\n' "$path"
    cat -- "$root/$path" || return $?
  done
}
EXECUTABLE
  printf 'release_fixture_consume %q %q' "$release_component $tag $architecture" "$c$release_root" >> "$destination"
  for path in "${release_persistent_paths[@]}"; do printf ' %q' "$path" >> "$destination"; done
  printf '\n' >> "$destination"
  # Deliberately nonexecutable input: the publication owner supplies mode0755.
  chmod 0644 "$destination"
}

release_executable_model() {
  release_arch=$(cat "$c/architecture")
  release_member=$(cat "$c/member")
  if [[ -s "$c/pin" ]]; then
    export var_appversion
    var_appversion=$(cat "$c/pin")
  else
    unset var_appversion
  fi
  printf '%s\n' "$APP|$NSAPP|${var_appversion:-latest}" >> "$c/identities"
  : > "$c/attempt-requests"
  if [[ "$APP_FAULT" == version-producer ]]; then
    # Ordering injection only; ordinary pin cases use the actual identity owner.
    _app_release_version() {
      printf '%s\n' "$*" >> "$c/version-producer"
      return 37
    }
  fi
  dpkg() {
    if [[ "$*" == --print-architecture ]]; then
      [[ "$APP_FAULT" != arch-failure ]] || return 38
      if [[ "$APP_FAULT" == unsupported ]]; then printf 'riscv64\n'; else printf '%s\n' "$release_arch"; fi
    else
      printf 'dpkg %s\n' "$*" >> "$c/package-payload"
      return 96
    fi
  }
  apt() {
    printf '%s\n' "$*" >> "$c/packages"
    [[ "$*" == "${release_dependency_install:-no-package-operation}" ]] || {
      printf 'apt %s\n' "$*" >> "$c/package-payload"
      return 96
    }
  }
  _deploy_release_deb() {
    printf 'package publisher %s\n' "$*" >> "$c/package-payload"
    return 96
  }
  curl() {
    local output='' format='' url='' tag=v2.0.0 body asset architecture separator=''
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
    printf '%s\n' "$url" >> "$c/requests"
    printf '%s\n' "$url" >> "$c/attempt-requests"
    case "$APP_FAULT" in
      checker-one)
        printf 200
        return 1
        ;;
      checker22)
        printf 200
        return 22
        ;;
    esac
    case "$url" in
      "https://api.github.com/repos/$release_repo/releases/latest")
        [[ $(grep -c '/releases/latest$' "$c/attempt-requests") == 1 ]] || tag=v9.0.0
        ;;
      "https://api.github.com/repos/$release_repo/releases/tags/"*) tag=${url##*/} ;;
      *) return 64 ;;
    esac
    body="{\"tag_name\":\"$tag\",\"assets\":["
    for architecture in amd64 arm64; do
      asset=$(release_executable_asset "$architecture" "$tag") || return $?
      body+="$separator{\"name\":\"$asset\",\"browser_download_url\":\"https://fixture.invalid/$tag/$architecture/$asset\"}"
      separator=,
    done
    body+=']}'
    [[ "$APP_FAULT" != malformed ]] || body='{"tag_name":null}'
    if [[ -n "$output" ]]; then printf '%s' "$body" > "$output"; else printf '%s' "$body"; fi
    [[ -z "$format" ]] || printf 200
  }
  curl_download() {
    local destination=$1 url=$2 tail tag architecture asset wrapper tree
    printf '%s\n' "$url" >> "$c/downloads"
    [[ "$APP_FAULT" != transport ]] || return 22
    if [[ "$APP_FAULT" == partial ]]; then
      printf 'par' > "$destination" || return $?
      stat -c 'partial-bytes=%s' "$destination" >> "$c/partial-writes" || return $?
      return 22
    fi
    tail=${url#https://fixture.invalid/}
    IFS=/ read -r tag architecture asset <<< "$tail"
    [[ "$asset" == "$(release_executable_asset "$architecture" "$tag")" ]] || return 64
    if [[ "$release_format" == raw ]]; then
      command cp -- "$c/payload/$tag/$architecture/executable" "$destination"
      return $?
    fi
    if [[ "$APP_FAULT" == corrupt ]]; then
      printf 'not an archive\n' > "$destination"
      return
    fi
    wrapper=${asset%.tar.gz}
    tree="$c/payload/$tag/$architecture"
    case "$APP_FAULT" in
      missing | wrong-member | member-empty | member-link) tree="$c/$APP_FAULT/$tag/$architecture" ;;
    esac
    tar -czf "$destination" -C "$tree" "$wrapper"
  }
  mv() {
    local source=${*: -2:1} destination=${!#}
    if [[ "$APP_FAULT" == publish-binary && "$destination" == "$release_root/$release_member" &&
      ("$source" == */.gh-binary.*/new || "$source" == */.asset-file.*) ]] ||
      [[ "$APP_FAULT" == publish-marker && "$source" == "$c/home/.gh-marker."* && "$destination" == "$c/home/.$release_component" ]]; then
      printf '%s\n' "$APP_FAULT" >> "$c/publication-faults"
      return 43
    fi
    command mv "$@"
  }
  ln() {
    if [[ "${!#}" == "$release_root/$release_consumer" ]]; then
      printf '%s\n' "$*" >> "$c/links"
    fi
    command ln "$@"
  }
  systemctl() {
    printf '%s\n' "$*" >> "$c/services"
    [[ "${!#}" == "$release_service" ]] || return 64
    case "$1" in
      stop) ;;
      start | enable)
        # Execute the generated or preserved unit's literal consumer path/argv.
        python3 - "$c" "$release_service" << 'PY'
import configparser
from pathlib import Path
import shlex
import subprocess
import sys


def consume_unit(case, service):
    unit = configparser.ConfigParser(interpolation=None)
    unit.read(case / 'etc/systemd/system' / (service + '.service'))
    argv = shlex.split(unit['Service']['ExecStart'])
    (case / 'started-path').write_text(argv[0] + '\n')
    result = subprocess.run(argv, check=True, capture_output=True)
    (case / 'started-consumer').write_bytes(result.stdout)


if __name__ == '__main__':
    consume_unit(Path(sys.argv[1]), sys.argv[2])
PY
        ;;
      *) return 64 ;;
    esac
  }
}
runtime_hooks_model() { release_executable_model; }

runtime_hooks_setup() {
  local path tag architecture asset wrapper tree kind installed=v1.0.0
  release_member=$(release_executable_member "$release_arch")
  mkdir -p "$c$release_root"
  printf '%s\n' "$release_arch" > "$c/architecture"
  printf '%s\n' "$release_member" > "$c/member"
  for path in requests downloads package-payload packages identities pin partial-writes publication-faults version-producer links; do : > "$c/$path"; done
  release_tag=v2.0.0
  if [[ "$release_scenario" == pinned ]]; then
    release_tag=v1.5.0
    printf '%s\n' "$release_tag" > "$c/pin"
  fi
  for path in "${release_persistent_paths[@]}"; do
    mkdir -p "$(dirname "$c$release_root/$path")"
    printf 'operator input %s\n' "$path" > "$c$release_root/$path"
    chmod 0600 "$c$release_root/$path"
  done
  # Existing configuration belongs to update proof; fresh configuration is authored
  # by the original hook (the subsequent runtime slice covers install retries).
  if [[ "$role" == update && -n "${release_config_path:-}" ]]; then
    mkdir -p "$(dirname "$c$release_root/$release_config_path")"
    printf 'operator-owned configuration\n' > "$c$release_root/$release_config_path"
    chmod 0600 "$c$release_root/$release_config_path"
    cp -p "$c$release_root/$release_config_path" "$c/config-before"
  fi
  case "$release_scenario" in no-update | pending-same) installed=v2.0.0 ;; esac
  [[ "$release_scenario" != pending-same ]] || printf 'normal\n' > "$c/state/$pending_key"
  printf '%s\n' "${installed#v}" > "$c/home/.$release_component"
  release_executable_write "$c$release_root/$release_member" "$installed" "$release_arch"
  chmod 0755 "$c$release_root/$release_member"
  if [[ "$release_consumer" != "$release_member" ]]; then
    ln -s "$release_root/$release_member" "$c$release_root/$release_consumer"
  fi
  cp -p "$c$release_root/$release_member" "$c/executable-before"
  cp -p "$c/home/.$release_component" "$c/marker-before"
  "$c$release_root/$release_member" > "$c/consumer-before"
  if [[ "$role" == update ]]; then
    printf '[Service]\nExecStart=%s/%s --operator-option\n' "$release_root" "$release_consumer" > "$c/etc/systemd/system/$release_service.service"
    cp -p "$c/etc/systemd/system/$release_service.service" "$c/unit-before"
  fi
  for tag in v1.5.0 v2.0.0 v9.0.0; do
    for architecture in amd64 arm64; do
      tree="$c/payload/$tag/$architecture"
      mkdir -p "$tree"
      release_executable_write "$tree/executable" "$tag" "$architecture"
      [[ "$release_format" == archive ]] || continue
      asset=$(release_executable_asset "$architecture" "$tag")
      wrapper=${asset%.tar.gz}
      mkdir -p "$tree/$wrapper"
      cp "$tree/executable" "$tree/$wrapper/$release_member"
      printf 'upstream documentation\n' > "$tree/$wrapper/README.md"
      # Incoming persistent defaults must never reach live application storage.
      for path in "${release_persistent_paths[@]}"; do
        mkdir -p "$(dirname "$tree/$wrapper/$path")"
        printf 'incoming default\n' > "$tree/$wrapper/$path"
      done
      for kind in missing wrong-member member-empty member-link; do
        mkdir -p "$c/$kind/$tag/$architecture"
        cp -a "$tree/$wrapper" "$c/$kind/$tag/$architecture/"
        rm -- "$c/$kind/$tag/$architecture/$wrapper/$release_member"
      done
      cp "$tree/executable" "$c/wrong-member/$tag/$architecture/$wrapper/not-$release_member"
      : > "$c/member-empty/$tag/$architecture/$wrapper/$release_member"
      ln -s README.md "$c/member-link/$tag/$architecture/$wrapper/$release_member"
    done
  done
  bash "$c/payload/$release_tag/$release_arch/executable" > "$c/consumer-selected"
}

runtime_hooks_expected() {
  case "$fault" in
    checker-one | checker22 | malformed) expected=22 ;;
    version-producer) expected=37 ;;
    arch-failure) expected=38 ;;
    unsupported) expected=65 ;;
    transport | partial) expected=250 ;;
    corrupt) expected=251 ;;
    missing | wrong-member | member-empty | member-link) expected=252 ;;
    publish-binary)
      expected=43
      [[ "$release_format" != raw ]] || expected=252
      ;;
    publish-marker) expected=43 ;;
  esac
}

release_executable_state_assert() {
  local path
  for path in "${release_persistent_paths[@]}"; do
    check "$(cat "$c$release_root/$path")" "operator input $path" "$app/$variant persistent $path bytes"
    check "$(stat -c %a "$c$release_root/$path")" 600 "$app/$variant persistent $path mode"
  done
  if [[ -f "$c/unit-before" ]]; then
    check "$(cmp -s "$c/unit-before" "$c/etc/systemd/system/$release_service.service" && printf same || printf changed)" same "$app/$variant existing unit preserved"
  fi
  if [[ -f "$c/config-before" ]]; then
    check "$(cmp -s "$c/config-before" "$c$release_root/$release_config_path" && printf same || printf changed)" same "$app/$variant existing configuration preserved"
    check "$(stat -c %a "$c$release_root/$release_config_path")" 600 "$app/$variant existing configuration mode"
  fi
  check "$(stat -c %s "$c/package-payload")" 0 "$app/$variant no raw/archive payload reaches package installation"
  if [[ "$release_format" == archive ]]; then
    check "$(test -e "$c$release_root/README.md" && printf present || printf absent)" absent "$app/$variant archive siblings not published"
  fi
}

release_executable_selected_assert() {
  local asset executable
  asset=$(release_executable_asset "$release_arch" "$release_tag")
  executable=$(release_executable_path)
  check "$(cmp -s "$c/payload/$release_tag/$release_arch/executable" "$c$executable" && printf same || printf changed)" same "$app/$variant exact selected executable bytes"
  check "$(stat -c %a "$c$executable")" 755 "$app/$variant executable publication mode"
  check "$(cat "$c/home/.$release_component")" "${release_tag#v}" "$app/$variant selected component marker"
  check "$(cat "$c/started-path")" "$release_root/$release_consumer" "$app/$variant unit consumes published path"
  check "$(cmp -s "$c/consumer-selected" "$c/started-consumer" && printf same || printf changed)" same "$app/$variant controlled service consumer receives selected bytes and persistent inputs"
  check "$(tail -n 1 "$c/downloads")" "https://fixture.invalid/$release_tag/$release_arch/$asset" "$app/$variant correct architecture asset"
  check "$(grep -c '/v9.0.0/' "$c/downloads" || true)" 0 "$app/$variant moving latest not reselected"
  if [[ "$release_consumer" != "$release_member" ]]; then
    check "$(readlink "$c$release_root/$release_consumer")" "$release_root/$release_member" "$app/$variant canonical consumer link"
    check "$(wc -l < "$c/links")" 1 "$app/$variant link published once after executable success"
  fi
}

# A bundle initializes the framework twice, so the models record the identity on
# each pass. Every pass must see the one baked application name.
release_executable_identity_assert() {
  check "$(cut -d'|' -f1 "$c/identities" | sort -u)" "$release_display" "$app/$variant $1"
}

runtime_hooks_assert() {
  release_executable_state_assert
  local latest=1 tags=0 consumer_status=0
  [[ "$role" != update ]] || tags=1
  if [[ "$release_scenario" == pinned ]]; then
    latest=0
    tags=$([[ "$role" == install ]] && printf 1 || printf 2)
  fi
  case "$fault" in
    version-producer) latest=0 tags=0 ;;
    arch-failure | unsupported)
      tags=0
      [[ "$role" != install ]] || latest=0
      ;;
    checker-one | checker22) latest=3 tags=0 ;;
    malformed) tags=0 ;;
  esac
  [[ "$release_scenario" != no-update ]] || tags=0
  check "$(grep -c '/releases/latest$' "$c/requests" || true)" "$latest" "$app/$variant latest lookup ownership"
  check "$(grep -c "/releases/tags/$release_tag\$" "$c/requests" || true)" "$tags" "$app/$variant exact selected tag lookup"
  if [[ "$expected" == 0 && "$release_scenario" != no-update ]]; then
    release_executable_selected_assert
    if [[ "$role" == install ]]; then
      check "$(cat "$c/services")" "enable -q --now $release_service" "$app/$variant fresh consumer follows publication"
      release_executable_fresh_assert
    else
      check "$(cat "$c/services")" "$(printf 'stop %s\nstart %s' "$release_service" "$release_service")" "$app/$variant update service order"
    fi
  else
    check "$(cmp -s "$c/executable-before" "$c$release_root/$release_member" && printf same || printf changed)" same "$app/$variant previous executable retained"
    check "$(cmp -s "$c/marker-before" "$c/home/.$release_component" && printf same || printf changed)" same "$app/$variant previous marker retained"
    "$c$release_root/$release_member" > "$c/direct-consumer" || consumer_status=$?
    check "$consumer_status" 0 "$app/$variant retained executable remains invocable"
    check "$(cmp -s "$c/consumer-before" "$c/direct-consumer" && printf same || printf changed)" same "$app/$variant retained consumer still reads prior bytes and persistent inputs"
    check "$(stat -c %s "$c/links")" 0 "$app/$variant failed/no-op publication never relinks consumer"
    case "$release_scenario" in
      no-update | checker-one | checker22 | malformed | version-producer | arch-failure | unsupported)
        check "$(stat -c %s "$c/downloads")" 0 "$app/$variant admission failure/no-op precedes transfer"
        check "$(stat -c %s "$c/services")" 0 "$app/$variant admission failure/no-op precedes service effects"
        ;;
      *)
        if [[ "$role" == update ]]; then
          check "$(cat "$c/services")" "stop $release_service" "$app/$variant failed publication never starts consumer"
        else
          check "$(stat -c %s "$c/services")" 0 "$app/$variant failed install never starts consumer"
        fi
        ;;
    esac
  fi
  case "$fault" in
    partial) check "$(cat "$c/partial-writes")" partial-bytes=3 "$app/$variant partial download actually wrote bytes" ;;
    publish-binary | publish-marker) check "$(cat "$c/publication-faults")" "$fault" "$app/$variant actual publication fault reached" ;;
    version-producer) check "$(cat "$c/version-producer")" "$release_display latest" "$app/$variant failed identity producer checked before effects" ;;
  esac
  release_executable_identity_assert 'actual generated APP identity'
  sha256sum "$c/local/sbin/update" > "$c/updater-before-retry"
}

runtime_hooks_retry_assert() {
  release_executable_state_assert
  release_executable_selected_assert
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/updater-before-retry")" "$app/$variant retry uses identical frozen updater"
  check "$(grep -c 'redoing it' "$c/retry-output" || true)" 1 "$app/$variant retained pending forces retry"
}

release_executable_fresh_assert() { :; }
