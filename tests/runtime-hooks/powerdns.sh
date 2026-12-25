#!/usr/bin/env bash
# Actual cold INSERT and named SQL escaping; native SQLite, external PHP hash.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/addon-release.sh"
app=powerdns
script_type=lxc
release_app=poweradmin release_mode=tarball release_asset=unused
variants=(fresh)
hook_paths=()

powerdns_helper_observe() {
  # Called after the containing production install hook defines its own helper.
  escape_sql '' > "$c/helper-empty"
  escape_sql "O'Brien" > "$c/helper-apostrophe"
  escape_sql "$(cat "$c/helper-literal-input")" > "$c/helper-literal"
}
runtime_hooks_model() {
  addon_release_model
  if declare -F escape_sql > /dev/null; then
    printf 'present\n' > "$c/helper-before-hook"
  else
    printf 'absent\n' > "$c/helper-before-hook"
  fi
  apt() { printf '%s\n' "$*" >> "$c/packages"; }
  setup_php() { :; }
  setup_deb822_repo() { printf '%s\n' "$*" >> "$c/repositories"; }
  openssl() { printf 'FixtureEntropy12345678901234567890123456789012345678'; }
  php() {
    [[ "$1" == -r && "$3" == -- ]] || return 64
    cat "$c/password-hash"
  }
  a2enmod() { printf '%s\n' "$*" >> "$c/apache-modules"; }
  usermod() { printf '%s\n' "$*" >> "$c/users"; }
  systemctl() {
    printf '%s\n' "$*" >> "$c/services"
    if [[ "$*" == 'restart pdns apache2' ]]; then
      # No copied helper, SQL model or credential override enters this child.
      powerdns_helper_observe
      sqlite3 /opt/poweradmin/powerdns.db 'SELECT hex(password) FROM users;' > "$c/started-hash"
    fi
  }
}
runtime_hooks_setup() {
  mkdir -p "$c/etc/apt/preferences.d" "$c/etc/powerdns/pdns.d" "$c/etc/apache2/sites-enabled" \
    "$c/payload/sql/pdns/49" "$c/payload/config" "$c/payload/install"
  printf 'launch=\n' > "$c/etc/powerdns/pdns.conf"
  printf 'fixture default site\n' > "$c/etc/apache2/sites-enabled/000-default.conf"
  cat > "$c/payload/sql/poweradmin-sqlite-db-structure.sql" << 'SQL'
CREATE TABLE users (
  id INTEGER PRIMARY KEY,
  username TEXT NOT NULL,
  password TEXT NOT NULL,
  fullname TEXT NOT NULL,
  email TEXT NOT NULL,
  description TEXT,
  perm_templ INTEGER,
  active INTEGER,
  use_ldap INTEGER
);
SQL
  printf 'CREATE TABLE domains (id INTEGER PRIMARY KEY, name TEXT);\n' > "$c/payload/sql/pdns/49/schema.sqlite3.sql"
  # PHP is the supported external value producer; production still owns defaults.
  printf '%s' "hash'" > "$c/password-hash"
  cat >> "$c/password-hash" << 'HASH'
$argon2id$v=19$literal$(printf expanded)`printf expanded`\"; DROP TABLE users; --'
HASH
  # Command substitution strips the producer's trailing newline, as in production.
  local hash
  hash=$(cat "$c/password-hash")
  printf '%s' "$hash" > "$c/password-hash"
  cat > "$c/helper-literal-input" << 'VALUE'
$HOME $(printf expanded) `printf expanded` \ " * ? [x] ; 'quoted'
VALUE
  cat > "$c/helper-literal-expected" << 'VALUE'
$HOME $(printf expanded) `printf expanded` \ " * ? [x] ; ''quoted''
VALUE
  local value
  value=$(cat "$c/helper-literal-expected")
  printf '%s' "$value" > "$c/helper-literal-expected"
  : > "$c/requests"
  : > "$c/downloads"
}
runtime_hooks_assert() {
  local result status=0
  check "$(cat "$c/helper-before-hook" 2> /dev/null || true)" absent "$app/$mode no parent-shell SQL helper crosses exec"
  result=$(
    python3 - "$c" << 'PY'
import pathlib, sqlite3, sys
c = pathlib.Path(sys.argv[1])
db = sqlite3.connect(f'file:{c}/opt/poweradmin/powerdns.db?mode=ro', uri=True)
rows = db.execute('SELECT username, password, fullname, email, description, perm_templ, active, use_ldap FROM users').fetchall()
assert len(rows) == 1, rows
username, password, fullname, email, description, permission, active, ldap = rows[0]
assert password.encode() == (c / 'password-hash').read_bytes(), repr(password)
assert (username, fullname, email, description, permission, active, ldap) == (
    'admin', 'Administrator', 'admin@example.com', 'System Administrator', 1, 1, 0)
assert db.execute('SELECT COUNT(*) FROM domains').fetchone() == (0,)
assert (c / 'started-hash').read_text().strip() == password.encode().hex().upper()
print('exact SQL consumer bytes')
PY
  ) || status=$?
  check "$status" 0 "$app/$mode native SQLite consumer checks exact stored values"
  check "$result" 'exact SQL consumer bytes' "$app/$mode actual INSERT preserves literal PHP hash bytes"
  check "$(test -f "$c/helper-empty" && stat -c %s "$c/helper-empty" || true)" 0 "$app/$mode actual nested helper preserves empty string"
  check "$(cat "$c/helper-apostrophe" 2> /dev/null || true)" "O''Brien" "$app/$mode actual nested helper doubles apostrophe"
  check "$(cmp -s "$c/helper-literal-expected" "$c/helper-literal" && printf same || printf changed)" same "$app/$mode actual nested helper preserves literal shell-special bytes"
  if [[ "$rc" == 0 ]]; then
    check "$(cat "$c/services")" 'restart pdns apache2' "$app/$mode production service boundary reached after SQL initialization"
    check "$(cat "$c/home/.poweradmin")" 2.0.0 "$app/$mode real release owner publishes selected source"
    check "$(grep '^gsqlite3-database=' "$c/etc/powerdns/pdns.d/gsqlite3.conf")" gsqlite3-database=/opt/poweradmin/powerdns.db "$app/$mode daemon consumes the initialized native database path"
  fi
}
runtime_hooks_main "$@"
