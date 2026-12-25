#!/usr/bin/env bash
# shellcheck disable=SC2034 # Context and outputs consumed by the extracted recipe.
set -euo pipefail
ROOT=$(realpath "$(dirname "$0")/..")
systemd-detect-virt --vm --quiet
: "${TMPDIR:?disk-backed TMPDIR required}"
case "$(findmnt -rn -T "$TMPDIR" -o FSTYPE)" in '' | tmpfs | ramfs) exit 1 ;; esac

work=$(mktemp -d "$TMPDIR/maintenance-ta.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
curl() { :; }
# shellcheck source=/dev/null
source "$ROOT/scripts/lxc/tubearchivist.sh"
unset -f curl

if [[ -z ${var_lxc_ta_recipe:-} ]]; then
  printf '%s\n' 'FAIL: cold hooks have no shared, transportable deployment recipe' >&2
  exit 1
fi
printf '%s\n' "$var_lxc_ta_recipe" > "$work/recipe.sh"
bash -n "$work/recipe.sh"
# shellcheck source=/dev/null
source "$work/recipe.sh"
declare -F ta_recipe_main > /dev/null
printf '%s\n' 'PASS: transported recipe parses and provides its deployment entry'

msg_error() { printf '%s\n' "$*" >&2; }
ta_root="$work/tubearchivist" ta_port=8123 ta_has_port=no
ta_env="$ta_root/.env" ta_backend="$ta_root/backend"
mkdir -p "$ta_backend" "$ta_root/cache with spaces" "$work/external media"
ln -s "$work/external media" "$ta_root/media"
ln -s settings.env "$ta_env"
ln -s ../.env "$ta_backend/.env"
cat > "$ta_root/settings.env" << EOF
TA_APP_DIR=$ta_backend
TA_CACHE_DIR="$ta_root/cache with spaces"
TA_MEDIA_DIR=$ta_root/media
TA_HOST='https://ta.example http://localhost:8123'
TA_BACKEND_PORT="8080"
KEEP='\$(touch "$work/not-shell")'
MULTILINE="first
literal line"
EOF
chmod 0640 "$ta_root/settings.env"
ctx=$(ta_context)
jq -e '.port == "" and .private == "8080" and .keep == [".env", "backend/.env", "cache with spaces", "media", "settings.env"]' <<< "$ctx" > /dev/null
ta_migrate_env
ctx=$(ta_context)
jq -e '.port == "8123" and .private == ""' <<< "$ctx" > /dev/null
[[ -L "$ta_env" && -L "$ta_backend/.env" && ! -e "$work/not-shell" ]]
[[ $(stat -c %a "$ta_root/settings.env") == 640 ]]
printf '%s\n' 'PASS: native EnvironmentFile handles quotes, spaces, aliases and inert shell syntax; only the legacy port is migrated'

cat >> "$ta_root/settings.env" << 'EOF'
KEEP_LITERAL="...
TA_BACKEND_PORT=not a key
..."
TA_BACKEND_PORT=8080
EOF
cp "$ta_root/settings.env" "$work/before"
rc=0
ta_has_port=yes ta_migrate_env || rc=$?
[[ "$rc" == 65 ]]
cmp "$work/before" "$ta_root/settings.env"
printf '%s\n' 'PASS: an ambiguous textual edit refuses without changing the linked file'

check_container_storage() { :; }
publish_lxc_update_bundle() {
  [[ "$*" == 'update_script --script-id tubearchivist -- --requirements 4 6144 --' ]] || return 65
  return 42
}
LXC_REQUIRED_CPU=4 LXC_REQUIRED_RAM=6144
rc=0
(
  var_lxc_ta_recipe+=$'\nta_recipe_main() {\n  [[ "$*" == "update yes yes" ]] || return 79\n  local ta_cutover=$3\n  ta_prepare_deploy\n}'
  update_script
) || rc=$?
[[ "$rc" == 42 ]]
printf '%s\n' 'PASS: conditional source updater retains the native publication failure before recipe work'

mkdir -p "$work/appsettings/src"
cat > "$work/appsettings/src/config.py" << 'PY'
import os
from pathlib import Path

receipt = Path("persisted")

class AppConfig:
    def __init__(self):
        self.config = {"downloads": {"pot_provider_url": receipt.read_text()}}

    def update_config(self, data):
        if receipt.read_text():
            raise AssertionError("overwrote configured provider")
        if os.environ.get("FIXTURE_DROP") != "yes":
            receipt.write_text(data["downloads"]["pot_provider_url"])
PY
ta_manage() { test "$1 $2" = 'shell -c' && (cd "$work" && /usr/bin/python3 -B -c "$3"); }
: > "$work/persisted"
ta_configure_provider
[[ $(cat "$work/persisted") == http://127.0.0.1:4416 ]]
printf %s 'https://operator.example' > "$work/persisted"
ta_configure_provider
[[ $(cat "$work/persisted") == https://operator.example ]]
: > "$work/persisted"
if FIXTURE_DROP=yes ta_configure_provider > /dev/null 2>&1; then exit 1; fi
printf '%s\n' 'PASS: native Python executes the provider decision; fresh read checks persistence; custom URL is untouched'

failures=0
expect() {
  if "$@"; then printf 'PASS: %s\n' "$case_name"; else
    printf 'FAIL: %s\n' "$case_name" >&2
    failures=$((failures + 1))
  fi
}

missing_publisher() (
  local parsed_id='' parsed_count=0
  # Keep the real identity parser but model a framework without the publisher.
  # shellcheck source=/dev/null
  source "$ROOT/misc/bundle.func" || return "$?"
  declare -F publish_lxc_update_bundle > /dev/null || return 1
  unset -f publish_lxc_update_bundle
  declare -F _lxc_script_identity_args > /dev/null || return 1
  _lxc_script_identity_args parsed_id parsed_count --script-id tubearchivist -- || return "$?"
  [[ "$parsed_id:$parsed_count" == tubearchivist:3 ]] || return 1
  printf 'old updater\n' > "$work/old-updater"
  var_lxc_ta_recipe='ta_publish_recipe() { touch "$work/recipe-entered"; return 74; }'
  local status=0
  update_script > "$work/source.log" 2>&1 || status=$?
  printf 'stale source publisher status=%s\n' "$status"
  [[ "$status" == 65 && ! -e "$work/recipe-entered" && $(cat "$work/old-updater") == 'old updater' ]]
)
case_name='source paired with an identity-aware bundle owner without a publisher refuses before recipe or updater changes'
expect missing_publisher

fresh_python() (
  local scenario=$1 fresh="$work/fresh-$1" STD='' status=0
  local packages='' expected_status=71
  mkdir -p "$fresh/bin" "$fresh/home"
  export HOME="$fresh/home"
  # Relocate the absolute interpreter path along with the fresh install roots.
  # The package seam exposes real system Python, not a substitute parser.
  var_lxc_ta_recipe=$(sed -e "s|/usr/bin/python3|$fresh/bin/python3|g" \
    -e "s|/opt/tubearchivist|$fresh/source|g" -e "s|/usr/local/lib|$fresh/lib|g" \
    -e "s|/etc/|$fresh/etc/|g" "$work/recipe.sh") || return "$?"
  case "$scenario" in
    present)
      ln -s /usr/bin/python3 "$fresh/bin/python3"
      packages=runtime
      ;;
    failed)
      expected_status=42
      packages='install -y --no-install-recommends python3'
      ;;
    absent) packages=$'install -y --no-install-recommends python3\nruntime' ;;
    units | provider) expected_status=65 ;;
    inventory)
      expected_status=65
      packages='install -y --no-install-recommends python3'
      mkdir -p "$fresh/source"
      ln -s "$fresh/foreign" "$fresh/source/.venv"
      ;;
  esac
  : > "$fresh/packages"
  msg_info() { :; }
  msg_ok() { printf '%s\n' "$*"; }
  systemctl() {
    [[ "$1" == show && ! -s "$fresh/packages" ]] || return 80
    if [[ "$scenario" == units ]]; then
      printf 'LoadState=loaded\nFragmentPath=/foreign.service\nDropInPaths=\n'
    else
      printf 'LoadState=not-found\nFragmentPath=\nDropInPaths=\n'
    fi
  }
  ss() {
    [[ ! -s "$fresh/packages" ]] || return 80
    if [[ "$scenario" == provider ]]; then printf 'independent listener\n'; fi
  }
  apt() {
    case "$*" in
      'install -y --no-install-recommends python3')
        printf '%s\n' "$*" >> "$fresh/packages"
        [[ "$scenario" != failed ]] || return 42
        ln -s /usr/bin/python3 "$fresh/bin/python3"
        ;;
      'install -y build-essential git redis-server atomicparsley python3 libldap2-dev libsasl2-dev libssl-dev sqlite3 ffmpeg')
        printf 'runtime\n' >> "$fresh/packages"
        return 71 # Stop at the next package boundary, before writing app data.
        ;;
      *) return 81 ;;
    esac
  }
  install_script > "$fresh/output" 2>&1 || status=$?
  printf 'fresh Python scenario=%s status=%s\n' "$scenario" "$status"
  if [[ "$status" != "$expected_status" || $(cat "$fresh/packages") != "$packages" ]]; then
    cat "$fresh/output" >&2
    return 1
  fi
  [[ ! -e "$fresh/source/backend" && ! -e "$HOME/.tubearchivist-native-v1" ]] &&
    ! grep -qF 'Tube Archivist is ready' "$fresh/output" || return 1
  case "$scenario" in
    present | absent) [[ -s "$fresh/lib/tubearchivist-deploy.sh" ]] ;;
    inventory) [[ ! -e "$fresh/lib" ]] && grep -qF 'managed .venv is not a plain directory' "$fresh/output" ;;
    *) [[ ! -e "$fresh/lib" && ! -e "$fresh/source" && ! -e "$fresh/bin/python3" ]] ;;
  esac
)
for scenario in absent failed present units provider inventory; do
  case_name="fresh conditional install enforces Python prerequisite and admission order ($scenario)"
  expect fresh_python "$scenario"
done

# Use the installed recipe with only the filesystem roots relocated. Models
# below supply external release/build/service effects, not the deployment flow.
sed -e "s|/opt/tubearchivist|$work/native|g" -e "s|/etc/|$work/etc/|g" "$work/recipe.sh" > "$work/native.sh"
# shellcheck source=/dev/null
source "$work/native.sh"
mkdir -p "$work/native/"{backend,cache,media,'DB state','snapshot state'} "$work/etc/"{nginx/sites-enabled,systemd/system} "$work/home"
export HOME="$work/home"
ln -s '../DB state/db.sqlite3' "$work/native/cache/db.sqlite3"
ln -s 'snapshot state' "$work/native/snapshots"
cat > "$work/native/.env" << EOF
TA_HOST=http://localhost:8123
TA_APP_DIR=$work/native/backend
TA_CACHE_DIR="$work/native/cache"
TA_MEDIA_DIR="$work/native/media"
ES_SNAPSHOT_DIR="$work/native/snapshots"
TA_PORT=8123
EOF
/usr/bin/python3 - "$work/native/cache/db.sqlite3" << 'PY'
import sqlite3, sys
with sqlite3.connect(sys.argv[1]) as conn:
    conn.execute("CREATE TABLE important (id INTEGER)")
    conn.execute("INSERT INTO important VALUES (123)")
PY
for suffix in -wal -shm -journal; do printf 'retained\n' > "$work/native/DB state/db.sqlite3$suffix"; done
printf 'snapshot\n' > "$work/native/snapshot state/index-0"
case_name='native persistent inventory includes SQLite link target, sidecars and both snapshot paths'
ctx=$(ta_root="$work/native" ta_backend="$work/native/backend" ta_env="$work/native/.env" ta_context)
expect jq -e '.keep | (index("DB state/db.sqlite3") and index("DB state/db.sqlite3-wal") and index("DB state/db.sqlite3-shm") and index("DB state/db.sqlite3-journal") and index("snapshots") and index("snapshot state")) or false' <<< "$ctx"

msg_info() { :; }
msg_ok() { printf '%s\n' "$*" >> "$work/messages"; }
STD=''
apt() { :; }
fixture_release() {
  CHECK_UPDATE_RELEASE=v0.6.0
  [[ "$fault" != lookup ]] || return 28
  case "$fault" in lookup-17 | lookup-22) return "${fault#lookup-}" ;; esac
  [[ "$UPDATE_FORCE" == 1 || "$(cat "$HOME/.tubearchivist")" != 0.6.0 ]]
}
check_for_gh_release() { fixture_release; }
ta_build() {
  [[ "$1" == v0.6.0 ]] || return 66
  printf 'built\n' >> "$work/builds"
  printf '0.6.0\n' > "$HOME/.tubearchivist"
}
ta_build_provider() { :; }
ta_manage() { :; }
curl() {
  if [[ "${!#}" == */api/health/ ]]; then printf '"OK"'; else printf '{"version":"2.0.2"}'; fi
}
systemd-run() {
  local arg
  for arg in "$@"; do
    if [[ "$arg" == *'print(json.dumps('* ]]; then
      command systemd-run "$@"
      return
    fi
  done
  [[ "$fault" != worker ]] || return 69
  printf '{"celery@%s":{"ok":"pong"}}\n' "$(hostname)"
}
systemctl() {
  local unit=${2:-}
  case "$1" in
    show)
      if [[ "$unit" == nginx ]]; then
        if [[ "${!#}" == --value ]]; then printf 'active\n'; else printf 'ActiveState=active\nCanReload=yes\n'; fi
        return 0
      fi
      if [[ "$unit" == ta-bgutil && "${!#}" == --property=ActiveState,MainPID ]]; then
        printf 'ActiveState=active\nMainPID=12345\n'
        return 0
      fi
      if [[ "$unit" == ta-bgutil && "${!#}" == --value ]]; then
        printf 'loaded\n'
        return 0
      fi
      if [[ "$unit" == ta-bgutil && (! -f "$work/etc/systemd/system/$unit.service" || -f "$work/stale-provider") ]]; then
        printf 'LoadState=not-found\nFragmentPath=\nDropInPaths=\n'
        return 0
      fi
      printf 'LoadState=loaded\nFragmentPath=%s/etc/systemd/system/%s.service\nDropInPaths=\n' "$work" "$unit"
      printf 'User=root\nWorkingDirectory=%s/native/backend\nEnvironmentFiles=%s/native/.env (ignore_errors=no)\nEnvironment=PATH=%s/native/.venv/bin:/usr/local/bin:/usr/bin:/bin\nRootDirectory=\nRootImage=\n' "$work" "$work" "$work"
      ;;
    stop)
      printf '%s\n' "$*" >> "$work/stops"
      if [[ "$unit" == ta-bgutil ]]; then rm -f -- "$work/provider-started"; fi
      ;;
    start)
      if [[ "$unit" == ta-bgutil ]]; then : > "$work/provider-started"; fi
      if [[ "$unit" == tubearchivist-beat && "$fault" == beat ]]; then
        # A Type=simple child allows start/is-active to succeed before its init
        # exit; a notifying unit fails the start job itself.
        if grep -qx 'Type=notify' "$work/etc/systemd/system/$unit.service"; then
          command systemd-run --quiet --wait --pipe --collect -p Type=notify -p TimeoutStartSec=5 -- /bin/bash -c 'sleep 0.05; exit 58'
          return "$?"
        fi
      fi
      ;;
    reload)
      [[ "$fault" != reload ]] || exit 59
      : > "$work/reloaded"
      ;;
  esac
}
ss() {
  if [[ "${!#}" == 'sport = :4416' && -e "$work/provider-started" ]]; then
    printf 'LISTEN 0 511 127.0.0.1:4416 0.0.0.0:* users:(("node",pid=12345,fd=20))\n'
  fi
}

ta_root="$work/native" ta_backend="$work/native/backend" ta_env="$work/native/.env"
ta_units=(tubearchivist tubearchivist-celery tubearchivist-beat)
fault=none
ta_write_units
same_version_migrates() {
  [[ "$rc" == 0 && $(cat "$work/builds") == built ]] && grep -qx 'Tube Archivist is ready' "$work/messages"
}
run_update() {
  rc=0
  (ta_recipe_main update) > "$work/update.log" 2>&1 || rc=$?
}
printf '0.6.0\n' > "$HOME/.tubearchivist"
: > "$work/builds"
: > "$work/messages"
UPDATE_FORCE=0 FORCE_DEPLOY=0
run_update
case_name='a matching source marker alone still deploys and activates native services'
expect same_version_migrates
: > "$work/builds"
run_update
case_name='a completed same-version deployment is a no-op'
expect test "$rc:$(cat "$work/builds")" = '0:'

UPDATE_FORCE=1 FORCE_DEPLOY=1
for fault in worker beat; do
  : > "$work/messages"
  run_update
  case_name="$fault initialization failure is nonzero despite healthy web and provider"
  if [[ "$fault" == worker ]]; then expect test "$rc" = 69; else expect test "$rc" = 58; fi
  case_name="$fault failure never reports readiness"
  expect test "$(grep -c 'Tube Archivist is ready' "$work/messages" || :)" = 0
done

# The first unit publication succeeds, but the second rename fails before
# daemon-reload. The receiving manager still says the provider is not found.
mv() {
  if [[ "$fault" == unit-rename && "${!#}" == "$work/etc/systemd/system/tubearchivist.service" ]]; then return 56; fi
  command mv "$@"
}
rm -- "$work/etc/systemd/system/ta-bgutil.service"
rm -f -- "$work/provider-started"
: > "$work/stale-provider"
fault='unit-rename'
run_update
case_name='second unit rename failure leaves the first complete fragment and no activation receipt'
unit_partial() { [[ "$rc" == 56 && -s "$work/etc/systemd/system/ta-bgutil.service" && ! -e "$HOME/.tubearchivist-native-v1" ]]; }
expect unit_partial
fault=none
UPDATE_FORCE=0 FORCE_DEPLOY=0
run_update
case_name='ordinary retry admits its own partially published fragment before daemon-reload'
expect test "$rc:$(cat "$HOME/.tubearchivist-native-v1" 2> /dev/null || :)" = '0:0.6.0'
rm -- "$work/stale-provider"
UPDATE_FORCE=1 FORCE_DEPLOY=1
unset -f mv

admission_unchanged() {
  [[ "$rc" == "$1" && ! -s "$work/builds" && ! -s "$work/stops" && ! -s "$work/messages" ]] &&
    cmp -s "$work/admission-env" "$ta_env" && cmp -s "$work/admission-version" "$HOME/.tubearchivist" &&
    cmp -s "$work/admission-receipt" "$HOME/.tubearchivist-native-v1"
}
admission_run() {
  cp -- "$ta_env" "$work/admission-env"
  printf '0.5.12\n' > "$HOME/.tubearchivist"
  cp -- "$HOME/.tubearchivist" "$work/admission-version"
  cp -- "$HOME/.tubearchivist" "$HOME/.tubearchivist-native-v1"
  cp -- "$HOME/.tubearchivist-native-v1" "$work/admission-receipt"
  : > "$work/builds"
  : > "$work/stops"
  : > "$work/messages"
  run_update
  printf 'admission status=%s\n' "$rc"
}
# These retain the recipe unit's controlled checker seam, not provider proof.
# Both existing wrappers delegate fixture_release, whose due output remains the
# raw tag asserted by ta_build. Exercise its previously uncalled lookup failure.
for fault in lookup lookup-17 lookup-22; do
  admission_run
  expected_release_status=${fault#lookup-}
  [[ "$fault" != lookup ]] || expected_release_status=28
  case_name="emitted recipe preserves lookup status $expected_release_status before configuration, stop or build effects"
  expect admission_unchanged "$expected_release_status"
done
fault=none
overlap_refuses() (
  local path=$1
  mkdir -p "$path"
  cp -- "$work/native/DB state/db.sqlite3" "$path/db.sqlite3"
  printf 'TA_CACHE_DIR="%s"\n' "$path" >> "$ta_env"
  stat -c '%d:%i' "$path/db.sqlite3" > "$work/overlap-inode"
  sha256sum "$path/db.sqlite3" > "$work/overlap-hash"
  admission_run
  admission_unchanged 65 && stat -c '%d:%i' "$path/db.sqlite3" | cmp -s "$work/overlap-inode" - && sha256sum -c --quiet "$work/overlap-hash"
)
cp -- "$ta_env" "$work/standard-env"
case_name='configured SQLite cache cannot mask an ancestor of generated backend paths'
expect overlap_refuses "$ta_backend"
cp -- "$work/standard-env" "$ta_env"
case_name='configured SQLite cache cannot occupy a descendant of a generated backend path'
expect overlap_refuses "$ta_backend/static/retained"
cp -- "$work/standard-env" "$ta_env"

no_app_effects() { [[ "$rc" == 65 && ! -s "$work/builds" && ! -s "$work/stops" ]] && cmp -s "$work/before-unit" "$foreign"; }
fault=none
for unit in tubearchivist ta-bgutil; do
  foreign="$work/etc/systemd/system/$unit.service"
  cp "$foreign" "$work/stock-unit"
  printf '\n[Service]\nExecStartPre=/bin/true\nMemoryMax=1234567\n' >> "$foreign"
  cp "$foreign" "$work/before-unit"
  : > "$work/builds"
  : > "$work/stops"
  run_update
  case_name="operator-owned $unit is refused before stop/deploy and remains byte-identical"
  expect no_app_effects
  cp "$work/stock-unit" "$foreign"
done

if [[ -n ${TA_NATIVE_FIXTURES:-} ]]; then
  native_nginx_refuses() (
    local form=$1 conf="$work/etc/nginx/nginx.conf" site="$work/etc/nginx/sites-enabled/default"
    local independent="$work/etc/nginx/independent" selected=8123 spare=8124 include=''
    mkdir -p "$work/etc/nginx/sites-available"
    printf 'server { listen %s; }\n' "$selected" > "$work/etc/nginx/sites-available/default"
    if [[ "$form" == exact || "$form" == glob ]]; then
      ln -s ../sites-available/default "$site"
      if [[ "$form" == exact ]]; then include="include $site;"; else include="include ${site%/*}/*;"; fi
    else
      spare=$selected
    fi
    printf 'server { listen %s; return 200 "independent"; }\n' "$spare" > "$independent"
    {
      printf 'pid %s/nginx.pid; error_log stderr; events {} http { access_log off;\n' "$work"
      for directive in client_body proxy fastcgi uwsgi scgi; do printf '%s_temp_path %s/%s;\n' "$directive" "$work" "$directive"; done
      printf '%s include %s; }\n' "$include" "$independent"
    } > "$conf"
    cp -- "$conf" "$work/nginx-before"
    cp -- "$independent" "$work/independent-before"
    ta_legacy_site() { printf '8123\n'; }
    nginx() { "$TA_NATIVE_FIXTURES/nginx" -p "$work/" -c "$conf" -e stderr "$@"; }
    # Use the real Nginx parser, with only the stock-site fingerprint modeled.
    nginx -t > "$work/nginx-check" 2>&1 || {
      cat "$work/nginx-check"
      return 1
    }
    admission_run
    if [[ "$form" == glob ]]; then
      [[ "$rc" == 0 && ! -L "$site" && -f "$work/reloaded" ]] &&
        cmp -s "$work/nginx-before" "$conf" && cmp -s "$work/independent-before" "$independent" && nginx -t > /dev/null 2>&1
      return "$?"
    fi
    admission_unchanged 65 && cmp -s "$work/nginx-before" "$conf" && cmp -s "$work/independent-before" "$independent" &&
      { [[ "$form" == exact && -L "$site" ]] || [[ "$form" == absent && ! -L "$site" ]]; } && nginx -t > /dev/null 2>&1
  )
  case_name='native required Nginx include refuses before effects and stays valid'
  expect native_nginx_refuses exact
  rm -f -- "$work/etc/nginx/sites-enabled/"{default,.tubearchivist-retiring}
  case_name='native independent same-port Nginx route refuses even without any owned alias'
  expect native_nginx_refuses absent
  case_name='native optional Nginx glob allows retirement without changing the separate-port config'
  expect native_nginx_refuses glob
  rm -f -- "$work/reloaded" "$work/etc/nginx/sites-enabled/"{default,.tubearchivist-retiring}

  foreign_provider_refuses() (
    local unit="su-ta-review2-foreign-$$" provider="$TA_NATIVE_FIXTURES/opt/ta-bgutil/server" before after
    local node="$TA_NATIVE_FIXTURES/usr/bin/node"
    [[ -z $(command ss -H -ltn 'sport = :4416') ]] || return 1
    command systemd-run --unit="$unit" --quiet --collect -p RuntimeMaxSec=90 -p "WorkingDirectory=$provider" -- "$node" "$provider/build/main.js" --host 127.0.0.1 --port 4416 || return "$?"
    trap 'command systemctl stop "$unit"' EXIT
    command curl -fsS --retry 6 --retry-connrefused --retry-delay 1 --max-time 2 http://127.0.0.1:4416/ping | jq -e '.version == "2.0.2"' > /dev/null || return "$?"
    before=$(command systemctl show "$unit" -p MainPID --value) || return "$?"
    [[ "$before" != 0 ]] || return 1
    # No managed unit exists in the receiving fixture. Its modeled start
    # cannot be certified by the real, independent provider's reply.
    rm -- "$work/etc/systemd/system/ta-bgutil.service"
    ss() { command ss "$@"; }
    curl() { if [[ ${!#} == */ping ]]; then command curl "$@"; else printf '"OK"'; fi; }
    admission_run
    after=$(command systemctl show "$unit" -p MainPID --value) || return "$?"
    admission_unchanged 65 && [[ "$before" == "$after" && ! -e "$work/etc/systemd/system/ta-bgutil.service" ]] &&
      command curl -fsS --max-time 2 http://127.0.0.1:4416/ping | jq -e '.version == "2.0.2"' > /dev/null
  )
  case_name='foreign real BgUtil 2.0.2 socket is refused before effects without disturbing its unit'
  expect foreign_provider_refuses
  ta_write_units

  managed_provider_ready() (
    local provider="$TA_NATIVE_FIXTURES/opt/ta-bgutil/server" node="$TA_NATIVE_FIXTURES/usr/bin/node"
    [[ $(command systemctl show ta-bgutil -p LoadState --value) == not-found && -z $(command ss -H -ltn 'sport = :4416') ]] || return 1
    command systemd-run --unit=ta-bgutil --quiet --collect -p RuntimeMaxSec=45 -p "WorkingDirectory=$provider" -- "$node" "$provider/build/main.js" --host 127.0.0.1 --port 4416 || return "$?"
    trap 'command systemctl stop ta-bgutil' EXIT
    systemctl() { command systemctl "$@"; }
    ss() { command ss "$@"; }
    curl() { command curl "$@"; }
    ta_wait_provider
  )
  case_name='real BgUtil is ready when its actual systemd MainPID owns the healthy listener'
  expect managed_provider_ready
fi

# The site ownership fingerprint is orthogonal to the listener projection.
# Supply the ownership result and model nginx -T and the running socket.
ta_legacy_site() { printf '8123\n'; }
nginx() {
  [[ "$1" != -T ]] || {
    if [[ -L "$work/etc/nginx/sites-enabled/default" ]]; then
      printf '# configuration file %s/etc/nginx/nginx.conf:\nhttp { include %s/etc/nginx/sites-enabled/*; }\n' "$work" "$work"
      printf '# configuration file %s/etc/nginx/sites-enabled/default:\nserver { listen 8123; }\n' "$work"
    fi
    printf '# configuration file %s/etc/nginx/sites-enabled/independent:\n' "$work"
    cat "$work/independent"
  }
}
ss() {
  if [[ "${!#}" == 'sport = :4416' ]]; then
    printf 'LISTEN 0 511 127.0.0.1:4416 0.0.0.0:* users:(("node",pid=12345,fd=20))\n'
  elif [[ ! -e "$work/reloaded" ]]; then printf 'LISTEN previous Nginx\n'; fi
}
mkdir -p "$work/etc/nginx/sites-available"
touch "$work/etc/nginx/sites-available/default"
ln -s ../sites-available/default "$work/etc/nginx/sites-enabled/default"
printf 'server { listen 8123; }\n' > "$work/independent"
: > "$work/builds"
: > "$work/stops"
run_update
case_name='independent same-port route refuses before stopping or replacing the application'
expect test "$rc:$(cat "$work/builds")$(cat "$work/stops")" = '65:'
case_name='refused transfer leaves the old public alias intact'
expect test -L "$work/etc/nginx/sites-enabled/default"
[[ -L "$work/etc/nginx/sites-enabled/default" ]] || ln -s ../sites-available/default "$work/etc/nginx/sites-enabled/default"
printf 'server { listen 8124; }\n' > "$work/independent"
fault=reload
run_update
case_name='failed Nginx reload keeps original status'
expect test "$rc" = 59
case_name='interruption after disabling the alias keeps a durable socket retirement obligation'
expect test -L "$work/etc/nginx/sites-enabled/.tubearchivist-retiring"
UPDATE_FORCE=0 FORCE_DEPLOY=0
fault=none
run_update
case_name='ordinary retry reloads an interrupted handoff and preserves the independent site'
expect test "$rc:$(cat "$work/independent")" = '0:server { listen 8124; }'
case_name='retry verifies the public socket was released'
expect test -f "$work/reloaded"

# Feed the collected paths to the real replacement owner after a modeled
# downstream failure and on retry. Inspect the same DB/sidecar/snapshot inodes.
# shellcheck source=/dev/null
source "$ROOT/misc/tools.func"
check_for_gh_release() { fixture_release; }
mkdir -p "$work/archive/backend"
printf 'fresh code\n' > "$work/archive/backend/revision"
mapfile -t CLEAN_INSTALL_KEEP_PATHS < <(jq -er '.keep[]' <<< "$ctx")
state=("$work/native/cache/db.sqlite3" "$work/native/DB state/"db.sqlite3{,-wal,-shm,-journal} "$work/native/snapshots" "$work/native/snapshot state/index-0")
stat -c '%i %a %u %g' -- "${state[@]}" > "$work/state.before"
sha256sum -- "${state[2]}" "${state[3]}" "${state[4]}" "${state[6]}" > "$work/bytes.before"
persistent_state() {
  stat -c '%i %a %u %g' -- "${state[@]}" | cmp -s "$work/state.before" - && sha256sum -c --quiet "$work/bytes.before" &&
    /usr/bin/python3 -c 'import sqlite3, sys; from pathlib import Path; assert sqlite3.connect(Path(sys.argv[1]).as_uri() + "?mode=ro&immutable=1", uri=True).execute("SELECT id FROM important").fetchone() == (123,)' "${state[0]}"
}
for phase in failure retry; do
  _deploy_replace_contents "$work/archive" "$work/native" 1
  case_name="checked source replacement ($phase) retains database rows, sidecars, snapshot bytes and inode/metadata"
  expect persistent_state
done

# The common archive owner deliberately leaves unmentioned top-level dotfiles.
# Exercise the actual app build across that boundary, not a mock which always
# creates a successful venv regardless of the old generation.
rebuild_hidden_runtime() (
  # shellcheck source=/dev/null
  source "$work/recipe.sh"
  ta_root="$work/legacy-build" ta_backend="$work/legacy-build/backend"
  local archive="$work/legacy-archive"
  mkdir -p "$ta_root/.venv" "$archive/backend/config/management/commands" "$archive/frontend" "$archive/docker_assets"
  printf 'old environment\n' > "$ta_root/.venv/old-generation"
  touch "$archive/backend/config/management/commands/ta_stop_on_error.py" "$archive/docker_assets/backend_start.py"
  setup_uv() { :; }
  setup_nodejs() { :; }
  fetch_and_deploy_gh_release() {
    [[ $1 != tubearchivist ]] || _deploy_replace_contents "$archive" "$ta_root" "$CLEAN_INSTALL"
  }
  uv() {
    if [[ $1 == venv ]]; then
      [[ -f "$ta_root/.venv/old-generation" && "$*" == "venv --clear --python 3.14 $ta_root/.venv" ]] || return 2
      mv -- "$ta_root/.venv/old-generation" "$work/old-generation-observed"
      touch "$ta_root/.venv/new-generation"
    fi
  }
  npm() {
    if [[ $* == 'run build:deploy' ]]; then mkdir dist && touch dist/asset.js && printf 'html' > dist/index.html; fi
  }
  ta_build v0.6.0 || return "$?"
  [[ -f "$ta_root/.venv/new-generation" && ! -e "$ta_root/.venv/old-generation" ]]
)
case_name='app rebuild replaces the old hidden venv retained by the checked archive owner'
expect rebuild_hidden_runtime

if [[ -n ${TA_NATIVE_FIXTURES:-} ]]; then
  external_bind() (
    local rel=$1 mountout="$work/mounted media" status=0 identity
    mkdir -p "$ta_root/$rel" "$mountout"
    printf 'exact bind-backed bytes\n' > "$ta_root/$rel/sentinel"
    mount --bind "$ta_root/$rel" "$mountout" || return "$?"
    trap 'umount "$mountout"' EXIT
    identity=$(stat -c '%d:%i' "$mountout/sentinel") || return "$?"
    printf 'TA_MEDIA_DIR="%s"\n' "$mountout" >> "$ta_env"
    if [[ "$rel" == .venv/* ]]; then
      admission_run
      if ! admission_unchanged 65 || ! grep -q 'overlaps generated runtime path' "$work/update.log"; then
        tail -8 "$work/update.log" >&2
        printf 'effects: builds=%s stops=%s messages=%s\n' "$(wc -c < "$work/builds")" "$(wc -c < "$work/stops")" "$(wc -c < "$work/messages")" >&2
        return 1
      fi
    else
      ctx=$(ta_context) || status=$?
      if [[ "$status" == 0 ]]; then
        mapfile -t CLEAN_INSTALL_KEEP_PATHS < <(jq -er '.keep[]' <<< "$ctx")
        _deploy_replace_contents "$work/archive" "$ta_root" 1 || return "$?"
      elif [[ "$status" != 65 ]]; then
        return "$status"
      fi
    fi
    local identities
    identities=$(stat -c '%d:%i' "$mountout/sentinel" "$ta_root/$rel/sentinel") || return "$?"
    [[ "$identities" == "$identity"$'\n'"$identity" && $(cat "$mountout/sentinel") == 'exact bind-backed bytes' ]] &&
      cmp -s "$mountout/sentinel" "$ta_root/$rel/sentinel"
  )
  cp -- "$ta_env" "$work/bind-env"
  case_name='real external same-device bind preserves bytes and inode through both names during clean replacement'
  expect external_bind 'archive data'
  cp -- "$work/bind-env" "$ta_env"
  # Use the real socket inventory again, not the earlier reload model.
  unset -f ss nginx
  case_name='external media bind backed by managed .venv refuses before any rebuild'
  expect external_bind '.venv/archive data'
  cp -- "$work/bind-env" "$ta_env"
  unsafe_venv_refuses() (
    local kind=$1 runtime="$ta_root/.venv" data="$work/runtime-data"
    mkdir -p "$data"
    printf 'keep runtime target\n' > "$data/sentinel"
    if [[ "$kind" == link ]]; then
      ln -s "$data" "$runtime" || return "$?"
    else
      mkdir -p "$runtime/mounted"
      mount --bind "$data" "$runtime/mounted" || return "$?"
      trap 'umount "$runtime/mounted"' EXIT
    fi
    admission_run
    admission_unchanged 65 && [[ $(cat "$data/sentinel") == 'keep runtime target' ]]
  )
  # The preceding disposable venv backing retains its sentinel by design.
  mv -- "$ta_root/.venv" "$work/previous-runtime"
  case_name='mounted directory inside managed .venv refuses before any rebuild'
  expect unsafe_venv_refuses mount
  rmdir -- "$ta_root/.venv/mounted" "$ta_root/.venv"
  case_name='symlink at managed .venv refuses before any rebuild'
  expect unsafe_venv_refuses link
fi

printf 'Tube Archivist focused failures=%s\n' "$failures"
[[ "$failures" == 0 ]]
