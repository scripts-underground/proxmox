#!/usr/bin/env bash
# Native wrapped tar and controlled executable; no native repository/TLS claim.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/release-executable.sh"
app=kopia
release_display=Kopia
release_component=kopia
release_repo=kopia/kopia
release_service=kopia
release_format=archive
release_root=/opt/kopia
release_consumer=kopia
release_persistent_paths=(repository/blob config/repository.config config/ui-preferences.json 'custom state/cert.pem')
release_executable_asset() {
  local architecture=$1
  [[ "$architecture" != amd64 ]] || architecture=x64
  printf 'kopia-%s-linux-%s.tar.gz\n' "${2#v}" "$architecture"
}
release_executable_member() { printf 'kopia\n'; }

release_executable_fresh_assert() {
  check "$(grep -c -- '--tls-generate-cert' "$c/etc/systemd/system/kopia.service")" 1 "$app/$variant generated TLS command"
  check "$(grep -c -- '--server-username kopia --server-password kopia' "$c/etc/systemd/system/kopia.service")" 1 "$app/$variant existing UI credentials retained"
  check "$(grep -Ec -- '--without-password|--insecure' "$c/etc/systemd/system/kopia.service" || true)" 0 "$app/$variant no conflicting authentication flags"
  kopia_fixture_argv_assert
}

# Keep the representation callbacks intact. Only local test definitions are
# renamed here; service files and command arguments never enter eval.
for callback in runtime_hooks_setup runtime_hooks_expected runtime_hooks_failure_services_assert runtime_hooks_assert runtime_hooks_retry_assert release_executable_write; do
  eval "$(declare -f "$callback" | sed "1s/$callback/kopia_base_$callback/")"
done

release_executable_write() {
  kopia_base_release_executable_write "$@"
  printf 'printf '\''%%s\\0'\'' "$@" > %q\n' "$c/consumed-argv" >> "$1"
}

kopia_fixture_snapshot() {
  # Fixture-owned line parsing models native property JSON, not systemctl's
  # human display. Real systemd quoting/drop-ins still require the native gate.
  python3 - "$c" << 'PY'
import json
from pathlib import Path
import shlex
import sys


def snapshot(case):
    unit = case / 'etc/systemd/system/kopia.service'
    lines = unit.read_text().splitlines()
    argv = shlex.split([line[10:] for line in lines if line.startswith('ExecStart=')][-1])
    if (case / 'effective-custom').exists():
        argv = ['/opt/kopia/kopia', 'server', 'start', '--server-password', 'PRIVATE-SENTINEL']
    properties = {
        'GetUnit': ('o', ['/org/freedesktop/systemd1/unit/kopia_2eservice']),
        'FragmentPath': ('s', str(unit)),
        'DropInPaths': ('as', []),
        'LoadState': ('s', 'loaded'),
        'ActiveState': ('s', (case / 'activity').read_text().strip()),
        'ExecStart': ('a(sasbttttuii)', [[argv[0], argv, False, 0, 0, 0, 0, 0, 0, 0]]),
    }
    if (case / 'dropin').exists():
        properties['DropInPaths'] = ('as', [str(case / 'dropin')])
    if (case / 'foreign-fragment').exists():
        properties['FragmentPath'] = ('s', str(case / 'foreign-fragment'))
    (case / 'manager').mkdir(exist_ok=True)
    for name, (signature, data) in properties.items():
        (case / 'manager' / name).write_text(json.dumps({'type': signature, 'data': data}))
    (case / 'invalid-commands').mkdir(exist_ok=True)
    mutations = {'path': (0, 3), 'boolean': (2, 'false'), 'timestamp': (3, -1),
                 'pid': (7, 1.5), 'status': (9, '0'), 'argv': (1, ['bad\0argument'])}
    for name, (index, value) in mutations.items():
        command = list(properties['ExecStart'][1][0])
        command[index] = value
        (case / 'invalid-commands' / name).write_text(json.dumps({'type': 'a(sasbttttuii)', 'data': [command]}))


snapshot(Path(sys.argv[1]))
PY
}

kopia_fixture_model() {
  eval "$(declare -f systemctl | sed '1s/systemctl/kopia_base_systemctl/')"
  eval "$(declare -f mv | sed '1s/mv/kopia_base_mv/')"
  busctl() {
    local name=${!#} interface=Unit
    [[ "$1:$2" == --system:--json=short ]] || return 97
    if [[ "$3" == call ]]; then
      [[ "$*" == '--system --json=short call org.freedesktop.systemd1 /org/freedesktop/systemd1 org.freedesktop.systemd1.Manager GetUnit s kopia.service' ]] || return 97
      name=GetUnit
    else
      [[ "$name" != ExecStart ]] || interface=Service
      [[ "$#" == 7 && "$3" == get-property && "$4" == org.freedesktop.systemd1 &&
        "$5" == /org/freedesktop/systemd1/unit/kopia_2eservice && "$6" == "org.freedesktop.systemd1.$interface" ]] || return 97
    fi
    printf '%s\n' "$name" >> "$c/queries"
    if [[ "$APP_FAULT" == "compat-query-$name" ]]; then
      cat "$c/manager/$name"
      return 47
    fi
    if [[ "$APP_FAULT" == "compat-malformed-$name" ]]; then
      printf '{"type":"s","data":null}\n'
    elif [[ "$APP_FAULT" == compat-tuple && "$name" == ExecStart ]]; then
      printf '{"type":"a(sasbttttuii)","data":[["/opt/kopia/kopia",[1],false,0,0,0,0,0,0,0]]}\n'
    elif [[ "$APP_FAULT" == compat-multi-json && "$name" == ExecStart ]]; then
      cat "$c/manager/$name" "$c/manager/$name"
    elif [[ "$APP_FAULT" == compat-shape-* && "$name" == ExecStart ]]; then
      cat "$c/invalid-commands/${APP_FAULT#compat-shape-}"
    elif [[ "$APP_FAULT" == compat-not-loaded && "$name" == LoadState ]]; then
      printf '{"type":"s","data":"error"}\n'
    elif [[ "$APP_FAULT" == compat-bad-active && "$name" == ActiveState ]]; then
      printf '{"type":"s","data":"unknown"}\n'
    else
      cat "$c/manager/$name"
    fi
  }
  sed() {
    if [[ "$1" == 's|^ExecStart='* ]]; then
      if [[ "$APP_FAULT" == compat-write ]]; then
        printf partial
        return 53
      fi
      command sed "$@" || return $?
      if [[ "$APP_FAULT" == compat-race ]]; then
        printf '\n# concurrent operator edit\n' >> "$c/etc/systemd/system/kopia.service"
        command cp -p "$c/etc/systemd/system/kopia.service" "$c/raced-unit"
      fi
    else command sed "$@"; fi
  }
  mv() {
    if [[ "$APP_FAULT" == compat-rename && "${*: -2:1}" == */.kopia-compat.*/new ]]; then return 54; fi
    kopia_base_mv "$@"
  }
  systemctl() {
    if [[ "$1" == daemon-reload ]]; then
      printf '%s\n' "$*" >> "$c/services"
      [[ "$APP_FAULT" != compat-reload ]] || return 55
      [[ "$APP_FAULT" != compat-readback ]] || return 0
      kopia_fixture_snapshot
    elif [[ "$1" == restart ]]; then
      [[ "$APP_FAULT" != compat-restart ]] || return 56
      kopia_base_systemctl start "${!#}" || return $?
      sed -i '$s/^start /restart /' "$c/services"
    else kopia_base_systemctl "$@"; fi
  }
}
runtime_hooks_model() {
  release_executable_model
  kopia_fixture_model
  [[ "$APP_FAULT" != compat-old-checker ]] || APP_FAULT=checker22
}

kopia_fixture_setup() {
  local unit="$c/etc/systemd/system/kopia.service" old corrected command installed=2.0.0
  : > "$c/queries"
  printf 'active\n' > "$c/activity"
  [[ "$role" == update ]] || return 0
  if [[ "$release_scenario" == compat-* ]]; then
    corrected='/opt/kopia/kopia server start --address 0.0.0.0:80 --server-username kopia --server-password kopia --tls-generate-cert'
    old="$corrected --without-password"
    command=$old
    case "$release_scenario" in
      compat-corrected) command=$corrected ;;
      compat-custom | compat-custom-due | compat-dropin | compat-fragment)
        command='/opt/kopia/kopia server start --address 127.0.0.1:8080 --server-username operator --server-password "private '\''quotes'\''; $(touch SHOULD-NOT-EXIST)" --tls-generate-cert'
        ;;
      compat-custom-bad) command='/opt/kopia/kopia server start --server-password PRIVATE-SENTINEL --without-password' ;;
      compat-custom-bad-equals) command='/opt/kopia/kopia server start --server-password PRIVATE-SENTINEL --without-password=true --insecure=false' ;;
      compat-disabled) command='/opt/kopia/kopia server start --without-password=false' ;;
      compat-insecure) command='/opt/kopia/kopia server start --without-password --insecure' ;;
      compat-insecure-equals) command='/opt/kopia/kopia server start --without-password=true --insecure=true' ;;
    esac
    [[ "$release_scenario" != compat-old-inactive ]] || printf 'inactive\n' > "$c/activity"
    printf '[Service]\nWorkingDirectory=/opt/kopia\nEnvironment="KOPIA_PASSWORD=operator repository password"\nExecStart=%s\n# keep trailing bytes' "$command" > "$unit"
    chmod 0640 "$unit"
    if [[ "$command" == "$old" ]]; then command=$corrected; fi
    command=${command/ --without-password=true/}
    command=${command/ --without-password/}
    printf '[Service]\nWorkingDirectory=/opt/kopia\nEnvironment="KOPIA_PASSWORD=operator repository password"\nExecStart=%s\n# keep trailing bytes' "$command" > "$c/unit-expected"
    case "$release_scenario" in
      compat-duplicate) printf '\nExecStart=%s\n' "$old" >> "$unit" ;;
      compat-dropin | compat-stock-dropin)
        printf '[Service]\nEnvironment="FROM_DROPIN=retained"\n' > "$c/dropin"
        cp -p "$c/dropin" "$c/dropin-before"
        ;;
      compat-fragment) cp -p "$unit" "$c/foreign-fragment" ;;
      compat-symlink)
        mv "$unit" "$c/unit-target"
        ln -s "$c/unit-target" "$unit"
        ;;
      compat-effective-custom) : > "$c/effective-custom" ;;
    esac
    cp -p "$unit" "$c/unit-before"
    stat -Lc '%a:%u:%g' "$unit" > "$c/unit-metadata"
    [[ "$release_scenario" != compat-*-due ]] || installed=1.0.0
    printf '%s\n' "$installed" > "$c/home/.kopia"
    cp -p "$c/home/.kopia" "$c/marker-before"
    release_executable_write "$c/opt/kopia/kopia" "v$installed" "$release_arch"
    chmod 0755 "$c/opt/kopia/kopia"
    cp -p "$c/opt/kopia/kopia" "$c/executable-before"
    "$c/opt/kopia/kopia" > "$c/consumer-before"
  fi
  kopia_fixture_snapshot
}
runtime_hooks_setup() {
  kopia_base_runtime_hooks_setup
  kopia_fixture_setup
}

runtime_hooks_expected() {
  kopia_base_runtime_hooks_expected
  case "$release_scenario" in
    compat-query-*) expected=47 ;;
    compat-write) expected=53 ;;
    compat-rename) expected=54 ;;
    compat-reload) expected=55 ;;
    compat-restart) expected=56 ;;
    compat-old-checker) expected=22 ;;
    compat-old-active | compat-old-inactive | compat-old-due | compat-corrected | compat-custom | compat-custom-due | compat-dropin | compat-fragment | compat-effective-custom | compat-disabled | compat-insecure | compat-insecure-equals) expected=0 ;;
    compat-*) expected=65 ;;
  esac
}

kopia_fixture_argv_assert() {
  local result
  result=$(
    python3 - "$c" << 'PY'
from pathlib import Path
import shlex
import sys


def check_argv(case):
    line = next(line[10:] for line in (case / 'etc/systemd/system/kopia.service').read_text().splitlines() if line.startswith('ExecStart='))
    expected = [part.encode() for part in shlex.split(line)[1:]]
    actual = (case / 'consumed-argv').read_bytes().split(b'\0')[:-1]
    return 'same' if actual == expected else 'different'


print(check_argv(Path(sys.argv[1])))
PY
  )
  check "$result" same "$app/$variant literal service arguments reach the fixture binary"
}

kopia_fixture_state_assert() {
  local path
  for path in "${release_persistent_paths[@]}"; do
    check "$(cat "$c$release_root/$path")" "operator input $path" "$app/$variant persistent bytes $path"
    check "$(stat -c %a "$c$release_root/$path")" 600 "$app/$variant persistent mode $path"
  done
  check "$(stat -Lc '%a:%u:%g' "$c/etc/systemd/system/kopia.service")" "$(cat "$c/unit-metadata")" "$app/$variant unit mode/owner preserved"
  if [[ -f "$c/dropin-before" ]]; then
    check "$(cmp -s "$c/dropin-before" "$c/dropin" && printf same || printf changed)" same "$app/$variant drop-in bytes preserved"
  fi
}

kopia_fixture_prepare_retry() {
  # Operator correction is explicit and occurs only after rejection assertions.
  case "$release_scenario" in
    compat-custom-bad* | compat-duplicate | compat-symlink | compat-stock-dropin)
      if [[ -L "$c/etc/systemd/system/kopia.service" ]]; then rm "$c/etc/systemd/system/kopia.service"; fi
      cp "$c/unit-expected" "$c/etc/systemd/system/kopia.service"
      chmod 0640 "$c/etc/systemd/system/kopia.service"
      kopia_fixture_snapshot
      ;;
  esac
}

# The corrected unit is applied before the failed check is returned. Every other
# failure starts nothing.
runtime_hooks_failure_services_assert() {
  if [[ "$release_scenario" != compat-old-checker ]]; then kopia_base_runtime_hooks_failure_services_assert; fi
}

runtime_hooks_assert() {
  if [[ "$release_scenario" != compat-* ]]; then
    kopia_base_runtime_hooks_assert
    return
  fi
  local expected_unit="$c/unit-before" services=''
  case "$release_scenario" in
    compat-old-active | compat-old-checker)
      expected_unit="$c/unit-expected"
      services=$'daemon-reload\nrestart kopia'
      ;;
    compat-old-inactive | compat-reload | compat-readback | compat-restart)
      expected_unit="$c/unit-expected"
      services=daemon-reload
      ;;
    compat-race) expected_unit="$c/raced-unit" ;;
    compat-custom-due) services=$'stop kopia\nstart kopia' ;;
    compat-old-due)
      expected_unit="$c/unit-expected"
      services=$'daemon-reload\nrestart kopia\nstop kopia\nstart kopia'
      ;;
  esac
  check "$(cmp -s "$expected_unit" "$c/etc/systemd/system/kopia.service" && printf same || printf changed)" same "$app/$variant exact unit outcome"
  check "$(cat "$c/services")" "$services" "$app/$variant service lifecycle"
  if [[ "$release_scenario" == compat-*-due ]]; then
    release_executable_selected_assert
    kopia_fixture_argv_assert
  else
    check "$(stat -c %s "$c/downloads")" 0 "$app/$variant no binary deployment for compatibility-only outcome"
    check "$(cmp -s "$c/executable-before" "$c/opt/kopia/kopia" && printf same || printf changed)" same "$app/$variant previous binary retained"
    check "$(cmp -s "$c/marker-before" "$c/home/.kopia" && printf same || printf changed)" same "$app/$variant previous marker retained"
  fi
  check "$(find "$c/etc/systemd/system" -maxdepth 1 -name '.kopia-compat.*' | wc -l)" 0 "$app/$variant private stages retired"
  check "$(test -e SHOULD-NOT-EXIST && printf executed || printf literal)" literal "$app/$variant shell-looking argv remains data"
  kopia_fixture_private_assert
  kopia_fixture_state_assert
  [[ "$release_scenario" != compat-old-inactive ]] || check "$(cat "$c/activity")" inactive "$app/$variant inactive service remains inactive"
  if [[ "$services" == *restart* ]]; then kopia_fixture_argv_assert; fi
  if [[ "$expected" != 0 ]]; then
    [[ "$release_scenario" == compat-old-checker ]] ||
      check "$(grep -Ec '^(stop|start|restart) ' "$c/services" || true)" 0 "$app/$variant failure precedes service stop/deploy/start"
    kopia_fixture_prepare_retry
  fi
  sha256sum "$c/local/sbin/update" > "$c/updater-before-retry"
}

runtime_hooks_retry_assert() {
  if [[ "$release_scenario" != compat-* ]]; then
    kopia_base_runtime_hooks_retry_assert
    return
  fi
  kopia_fixture_state_assert
  release_executable_selected_assert
  kopia_fixture_argv_assert
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/updater-before-retry")" "$app/$variant retry keeps frozen updater"
  check "$(grep -c 'redoing it' "$c/retry-output" || true)" 1 "$app/$variant retained pending forces retry"
}

kopia_fixture_private_assert() {
  local path
  for path in output build.log errors.log; do
    if [[ -f "$c/$path" ]]; then
      check "$(grep -c PRIVATE-SENTINEL "$c/$path" || true)" 0 "$app/$variant $path omits command credentials"
    fi
  done
}

release_executable_variants
for scenario in old-active old-checker old-inactive old-due corrected custom custom-due dropin stock-dropin fragment effective-custom custom-bad custom-bad-equals disabled insecure insecure-equals duplicate race write rename reload readback restart symlink not-loaded bad-active tuple multi-json shape-path shape-boolean shape-timestamp shape-pid shape-status shape-argv; do
  variants+=("amd64:update:compat-$scenario")
done
for property in GetUnit FragmentPath DropInPaths LoadState ActiveState ExecStart; do
  variants+=("amd64:update:compat-query-$property" "amd64:update:compat-malformed-$property")
done
runtime_hooks_main "$@"
