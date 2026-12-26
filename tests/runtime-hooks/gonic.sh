#!/usr/bin/env bash
# Controlled raw executable consumers; native Gonic service proof is separate.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/release-executable.sh"
app=gonic
release_display=Gonic
release_component=gonic
release_repo=sentriz/gonic
release_service=gonic
release_format=raw
release_root=/opt/gonic
release_consumer=gonic
release_dependency_install='install -y ffmpeg'
release_persistent_paths=(music/track cache/transcode podcasts/episode playlists/operator.m3u 'custom state/gonic.db')
release_executable_asset() { printf 'gonic-linux-%s-%s\n' "$1" "$2"; }
release_executable_member() { printf 'gonic\n'; }
release_executable_fresh_assert() {
  check "$(grep -c -- '-playlists-path /opt/gonic/playlists' "$c/etc/systemd/system/gonic.service")" 1 "$app/$variant generated unit uses upstream playlists flag"
  check "$(grep -c -- '-scan-at-start-enabled' "$c/etc/systemd/system/gonic.service")" 1 "$app/$variant generated unit enables startup scan"
  check "$(grep -c -- '-playlist-path\|WorkingDirectory=\|-db-path' "$c/etc/systemd/system/gonic.service" || true)" 0 "$app/$variant no legacy flag or database relocation"
  gonic_fixture_argv_assert
}

# Retain the representation slice's complete callbacks and add service cases in
# this member only. These are copies of test definitions, never unit/argv input.
for callback in runtime_hooks_setup runtime_hooks_expected runtime_hooks_failure_services_assert runtime_hooks_assert runtime_hooks_retry_assert release_executable_write; do
  eval "$(declare -f "$callback" | sed "1s/$callback/gonic_base_$callback/")"
done

release_executable_write() {
  gonic_base_release_executable_write "$@"
  printf 'printf '\''%%s\\0'\'' "$@" > %q\n' "$c/consumed-argv" >> "$1"
}

gonic_fixture_snapshot() {
  # This models native JSON from fixture-owned source lines, not systemctl's
  # human rendering. Actual systemd quoting/drop-ins are a separate native gate.
  python3 - "$c" << 'PY'
import json
from pathlib import Path
import shlex
import sys


def snapshot(case):
    unit = case / 'etc/systemd/system/gonic.service'
    lines = unit.read_text().splitlines()
    argv = shlex.split([line[10:] for line in lines if line.startswith('ExecStart=')][-1])
    if (case / 'effective-custom').exists():
        argv = ['/opt/gonic/gonic', '-playlists-path', 'literal custom playlists']
    properties = {
        'GetUnit': ('o', ['/org/freedesktop/systemd1/unit/gonic_2eservice']),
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

gonic_fixture_model() {
  eval "$(declare -f systemctl | sed '1s/systemctl/gonic_base_systemctl/')"
  eval "$(declare -f mv | sed '1s/mv/gonic_base_mv/')"
  busctl() {
    local name=${!#} interface=Unit
    [[ "$1:$2" == --system:--json=short ]] || return 97
    if [[ "$3" == call ]]; then
      [[ "$*" == '--system --json=short call org.freedesktop.systemd1 /org/freedesktop/systemd1 org.freedesktop.systemd1.Manager GetUnit s gonic.service' ]] || return 97
      name=GetUnit
    else
      [[ "$name" != ExecStart ]] || interface=Service
      [[ "$#" == 7 && "$3" == get-property && "$4" == org.freedesktop.systemd1 &&
        "$5" == /org/freedesktop/systemd1/unit/gonic_2eservice && "$6" == "org.freedesktop.systemd1.$interface" ]] || return 97
    fi
    printf '%s\n' "$name" >> "$c/queries"
    if [[ "$APP_FAULT" == "compat-query-$name" ]]; then
      cat "$c/manager/$name"
      return 47
    fi
    if [[ "$APP_FAULT" == "compat-malformed-$name" ]]; then
      printf '{"type":"s","data":null}\n'
    elif [[ "$APP_FAULT" == compat-tuple && "$name" == ExecStart ]]; then
      printf '{"type":"a(sasbttttuii)","data":[["/opt/gonic/gonic",[1],false,0,0,0,0,0,0,0]]}\n'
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
        printf '\n# concurrent operator edit\n' >> "$c/etc/systemd/system/gonic.service"
        command cp -p "$c/etc/systemd/system/gonic.service" "$c/raced-unit"
      fi
    else command sed "$@"; fi
  }
  mv() {
    if [[ "$APP_FAULT" == compat-rename && "${*: -2:1}" == */.gonic-compat.*/new ]]; then return 54; fi
    gonic_base_mv "$@"
  }
  systemctl() {
    if [[ "$1" == daemon-reload ]]; then
      printf '%s\n' "$*" >> "$c/services"
      [[ "$APP_FAULT" != compat-reload ]] || return 55
      [[ "$APP_FAULT" != compat-readback ]] || return 0
      gonic_fixture_snapshot
    elif [[ "$1" == restart ]]; then
      [[ "$APP_FAULT" != compat-restart ]] || return 56
      gonic_base_systemctl start "${!#}" || return $?
      # Preserve the actual requested action while reusing the fixture consumer.
      sed -i '$s/^start /restart /' "$c/services"
    else gonic_base_systemctl "$@"; fi
  }
}
runtime_hooks_model() {
  release_executable_model
  gonic_fixture_model
  [[ "$APP_FAULT" != compat-old-checker ]] || APP_FAULT=checker22
}

gonic_fixture_setup() {
  local unit="$c/etc/systemd/system/gonic.service" old intermediate corrected command installed=2.0.0
  : > "$c/queries"
  printf 'active\n' > "$c/activity"
  [[ "$role" == update ]] || return 0
  if [[ "$release_scenario" == compat-* ]]; then
    old='/opt/gonic/gonic -music-path /opt/gonic/music -cache-path /opt/gonic/cache -podcast-path /opt/gonic/podcasts -playlist-path /opt/gonic/playlists -listen-addr :80'
    intermediate=${old/-playlist-path/-playlists-path}
    corrected="$intermediate -scan-at-start-enabled"
    command=$old
    case "$release_scenario" in
      compat-intermediate) command=$intermediate ;;
      compat-corrected) command=$corrected ;;
      compat-custom | compat-custom-due | compat-dropin | compat-fragment)
        command='/opt/gonic/gonic -playlists-path "/opt/gonic/playlists" -db-path "/opt/gonic/custom state/gonic.db" --literal "spaces, '\''quotes'\''; $(touch SHOULD-NOT-EXIST)"'
        ;;
      compat-custom-bad) command='/opt/gonic/gonic --playlist-path="custom playlists" -db-path "custom state/gonic.db"' ;;
      compat-custom-bad-short-equals) command='/opt/gonic/gonic -playlist-path="custom playlists"' ;;
      compat-custom-bad-long) command='/opt/gonic/gonic --playlist-path "custom playlists"' ;;
    esac
    [[ "$release_scenario" != compat-old-inactive ]] || printf 'inactive\n' > "$c/activity"
    printf '[Service]\nWorkingDirectory=/opt/gonic\nEnvironment="OPERATOR=keep me"\nExecStart=%s\n# keep trailing bytes' "$command" > "$unit"
    chmod 0640 "$unit"
    # The expected edit changes only the reviewed command, including no final LF.
    if [[ "$command" == "$old" || "$command" == "$intermediate" ]]; then command=$corrected; fi
    command=${command/--playlist-path=/--playlists-path=}
    command=${command/-playlist-path=/-playlists-path=}
    command=${command/--playlist-path /--playlists-path }
    printf '[Service]\nWorkingDirectory=/opt/gonic\nEnvironment="OPERATOR=keep me"\nExecStart=%s\n# keep trailing bytes' "$command" > "$c/unit-expected"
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
    # Same-release repair must not depend on a new upstream release.
    [[ "$release_scenario" != compat-*-due ]] || installed=1.0.0
    printf '%s\n' "$installed" > "$c/home/.gonic"
    cp -p "$c/home/.gonic" "$c/marker-before"
    release_executable_write "$c/opt/gonic/gonic" "v$installed" "$release_arch"
    chmod 0755 "$c/opt/gonic/gonic"
    cp -p "$c/opt/gonic/gonic" "$c/executable-before"
    "$c/opt/gonic/gonic" > "$c/consumer-before"
  fi
  gonic_fixture_snapshot
}
runtime_hooks_setup() {
  gonic_base_runtime_hooks_setup
  gonic_fixture_setup
}

runtime_hooks_expected() {
  gonic_base_runtime_hooks_expected
  case "$release_scenario" in
    compat-query-*) expected=47 ;;
    compat-write) expected=53 ;;
    compat-rename) expected=54 ;;
    compat-reload) expected=55 ;;
    compat-restart) expected=56 ;;
    compat-old-checker) expected=22 ;;
    compat-old-active | compat-old-inactive | compat-old-due | compat-intermediate | compat-corrected | compat-custom | compat-custom-due | compat-dropin | compat-fragment | compat-effective-custom) expected=0 ;;
    compat-*) expected=65 ;;
  esac
}

gonic_fixture_argv_assert() {
  local result
  result=$(
    python3 - "$c" << 'PY'
from pathlib import Path
import shlex
import sys


def check_argv(case):
    line = next(line[10:] for line in (case / 'etc/systemd/system/gonic.service').read_text().splitlines() if line.startswith('ExecStart='))
    expected = [part.encode() for part in shlex.split(line)[1:]]
    actual = (case / 'consumed-argv').read_bytes().split(b'\0')[:-1]
    return 'same' if actual == expected else 'different'


print(check_argv(Path(sys.argv[1])))
PY
  )
  check "$result" same "$app/$variant literal service arguments reach the fixture binary"
}

gonic_fixture_state_assert() {
  local path
  for path in "${release_persistent_paths[@]}"; do
    check "$(cat "$c$release_root/$path")" "operator input $path" "$app/$variant persistent bytes $path"
    check "$(stat -c %a "$c$release_root/$path")" 600 "$app/$variant persistent mode $path"
  done
  check "$(stat -Lc '%a:%u:%g' "$c/etc/systemd/system/gonic.service")" "$(cat "$c/unit-metadata")" "$app/$variant unit mode/owner preserved"
  if [[ -f "$c/dropin-before" ]]; then
    check "$(cmp -s "$c/dropin-before" "$c/dropin" && printf same || printf changed)" same "$app/$variant drop-in bytes preserved"
  fi
}

gonic_fixture_prepare_retry() {
  # Explicit operator repair of refused input, after all first-attempt assertions.
  # Transport/write/reload injections disappear with APP_FAULT in the next child.
  case "$release_scenario" in
    compat-custom-bad* | compat-duplicate | compat-symlink | compat-stock-dropin)
      if [[ -L "$c/etc/systemd/system/gonic.service" ]]; then rm "$c/etc/systemd/system/gonic.service"; fi
      cp "$c/unit-expected" "$c/etc/systemd/system/gonic.service"
      chmod 0640 "$c/etc/systemd/system/gonic.service"
      gonic_fixture_snapshot
      ;;
  esac
}

# The corrected unit is applied before the failed check is returned. Every other
# failure starts nothing.
runtime_hooks_failure_services_assert() {
  if [[ "$release_scenario" != compat-old-checker ]]; then gonic_base_runtime_hooks_failure_services_assert; fi
}

runtime_hooks_assert() {
  if [[ "$release_scenario" != compat-* ]]; then
    gonic_base_runtime_hooks_assert
    return
  fi
  local expected_unit="$c/unit-before" services='' path
  case "$release_scenario" in
    compat-old-active | compat-old-checker | compat-intermediate)
      expected_unit="$c/unit-expected"
      services=$'daemon-reload\nrestart gonic'
      ;;
    compat-old-inactive | compat-reload | compat-readback | compat-restart)
      expected_unit="$c/unit-expected"
      services=daemon-reload
      ;;
    compat-race) expected_unit="$c/raced-unit" ;;
    compat-custom-due) services=$'stop gonic\nstart gonic' ;;
    compat-old-due)
      expected_unit="$c/unit-expected"
      services=$'daemon-reload\nrestart gonic\nstop gonic\nstart gonic'
      ;;
  esac
  check "$(cmp -s "$expected_unit" "$c/etc/systemd/system/gonic.service" && printf same || printf changed)" same "$app/$variant exact unit outcome"
  check "$(cat "$c/services")" "$services" "$app/$variant service lifecycle"
  if [[ "$release_scenario" == compat-*-due ]]; then
    release_executable_selected_assert
    gonic_fixture_argv_assert
  else
    check "$(stat -c %s "$c/downloads")" 0 "$app/$variant no binary deployment for compatibility-only outcome"
    check "$(cmp -s "$c/executable-before" "$c/opt/gonic/gonic" && printf same || printf changed)" same "$app/$variant previous binary retained"
    check "$(cmp -s "$c/marker-before" "$c/home/.gonic" && printf same || printf changed)" same "$app/$variant previous marker retained"
  fi
  check "$(find "$c/etc/systemd/system" -maxdepth 1 -name '.gonic-compat.*' | wc -l)" 0 "$app/$variant private stages retired"
  check "$(test -e SHOULD-NOT-EXIST && printf executed || printf literal)" literal "$app/$variant shell-looking argv remains data"
  gonic_fixture_state_assert
  [[ "$release_scenario" != compat-old-inactive ]] || check "$(cat "$c/activity")" inactive "$app/$variant inactive service remains inactive"
  if [[ "$services" == *restart* ]]; then gonic_fixture_argv_assert; fi
  if [[ "$expected" != 0 ]]; then
    [[ "$release_scenario" == compat-old-checker ]] ||
      check "$(grep -Ec '^(stop|start|restart) ' "$c/services" || true)" 0 "$app/$variant failure precedes service stop/deploy/start"
    gonic_fixture_prepare_retry
  fi
  sha256sum "$c/local/sbin/update" > "$c/updater-before-retry"
}

runtime_hooks_retry_assert() {
  if [[ "$release_scenario" != compat-* ]]; then
    gonic_base_runtime_hooks_retry_assert
    return
  fi
  gonic_fixture_state_assert
  release_executable_selected_assert
  gonic_fixture_argv_assert
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/updater-before-retry")" "$app/$variant retry keeps frozen updater"
  check "$(grep -c 'redoing it' "$c/retry-output" || true)" 1 "$app/$variant retained pending forces retry"
}

release_executable_variants
for scenario in old-active old-checker old-inactive old-due intermediate corrected custom custom-due dropin stock-dropin fragment effective-custom custom-bad custom-bad-short-equals custom-bad-long duplicate race write rename reload readback restart symlink not-loaded bad-active tuple multi-json shape-path shape-boolean shape-timestamp shape-pid shape-status shape-argv; do
  variants+=("amd64:update:compat-$scenario")
done
for property in GetUnit FragmentPath DropInPaths LoadState ActiveState ExecStart; do
  variants+=("amd64:update:compat-query-$property" "amd64:update:compat-malformed-$property")
done
runtime_hooks_main "$@"
