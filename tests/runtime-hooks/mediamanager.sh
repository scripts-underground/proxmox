#!/usr/bin/env bash
# Public source input -> baked context -> cold hook -> native TOML consumer.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/addon-release.sh"
app=mediamanager
script_type=lxc
release_app=MediaManager release_mode=tarball release_asset=unused
variants=(default custom default-conflict custom-conflict)
hook_paths=()

runtime_hooks_variant() { role=install; }
runtime_hooks_model() {
  addon_release_model
  setup_yq() { :; }
  setup_postgresql_db() { export PG_DB_NAME PG_DB_USER PG_DB_PASS=fixture_db_secret; }
  openssl() { printf '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef\n'; }
  systemctl() {
    printf '%s\n' "$*" >> "$c/services"
    if [[ "$*" == 'enable -q --now mediamanager' ]]; then
      python3 - "$c" << 'PY'
import pathlib, sys, tomllib
c = pathlib.Path(sys.argv[1])
config = tomllib.loads(pathlib.Path('/opt/mm/config/config.toml').read_text())
(c / 'started-email').write_text('\n'.join(config['auth']['admin_emails']))
PY
    fi
  }
}
runtime_hooks_setup() {
  local email=admin@example.com
  case "$variant" in custom*) email=operator+media@sub.example.org ;; esac
  printf '%s' "$email" > "$c/expected-email"
  : > "$c/context.sh"
  case "$variant" in custom*) printf 'var_admin_email=%q\n' "$email" >> "$c/context.sh" ;; esac
  case "$variant" in *-conflict) printf 'var_lxc_admin_email=wrong@example.invalid\n' >> "$c/context.sh" ;; esac
  : > "$c/requests"
  : > "$c/downloads"
  mkdir -p "$c/payload/web/build" "$c/payload/media_manager" "$c/payload/alembic"
  printf 'selected frontend\n' > "$c/payload/web/build/index.html"
  printf 'selected backend\n' > "$c/payload/media_manager/main.py"
  printf 'migration fixture\n' > "$c/payload/alembic/env.py"
  cat > "$c/payload/config.example.toml" << 'TOML'
[auth]
token_secret = "replace-me"
admin_emails = ["admin@example.com", "other@example.com"]
[database]
host = "db"
user = "MediaManager"
password = "MediaManager"
dbname = "MediaManager"
[media]
path = "/data/media"
url = "http://localhost:8000"
TOML
  # Absolute uv invocation is an external installer effect, never the real tool.
  cat > "$c/local/bin/uv" << 'UV'
#!/bin/sh
printf '%s\n' "$*" >> "$APP_FIXTURE/uv-calls"
test "$*" = 'sync --locked --active -n -p cpython3.13 --managed-python'
UV
  chmod 0755 "$c/local/bin/uv"
}
mediamanager_completion() {
  # Separate source-side process: run real declarations, then the real host hook.
  env -i PATH="$PATH" HOME="$c/home" TMPDIR="$TMPDIR" bash -c '
    curl() { :; }
    source "$1/context.sh"
    source "$1/source.sh"
    msg_ok() { :; }
    post_install_script
  ' completion "$c"
}
runtime_hooks_assert() {
  local email parsed completion status=0
  email=$(cat "$c/expected-email")
  check "$(grep -c '\$var_admin_email' "$c/hooks.sh" || true)" 0 "$app/$variant cold hook never reads untransported public input"
  parsed=$(
    python3 - "$c/opt/mm/config/config.toml" << 'PY'
import pathlib, sys, tomllib
config = tomllib.loads(pathlib.Path(sys.argv[1]).read_text())
assert len(config['auth']['admin_emails']) == 1
print(config['auth']['admin_emails'][0], end='')
PY
  ) || status=$?
  check "$status" 0 "$app/$variant final configuration parses as native TOML"
  check "$parsed" "$email" "$app/$variant advertised email reaches final TOML exactly"
  check "$(cat "$c/started-email" 2> /dev/null || true)" "$email" "$app/$variant service-time TOML consumer sees public input"
  status=0
  completion=$(mediamanager_completion) || status=$?
  check "$status" 0 "$app/$variant real host completion hook returns successfully"
  check "$(printf '%s\n' "$completion" | grep -F 'Admin email:' || true)" " Admin email: $email" "$app/$variant host completion agrees with installed email"
  if [[ "$rc" == 0 ]]; then
    check "$(cat "$c/opt/mm/web/build/index.html")" 'selected frontend' "$app/$variant selected release reaches frontend consumer"
    check "$(cat "$c/opt/mm/media_manager/main.py")" 'selected backend' "$app/$variant selected release reaches backend consumer"
    check "$(cat "$c/uv-calls")" 'sync --locked --active -n -p cpython3.13 --managed-python' "$app/$variant external installer remains modeled"
    check "$(cat "$c/home/.mediamanager")" 2.0.0 "$app/$variant real release owner publishes marker"
  fi
}
runtime_hooks_main "$@"
