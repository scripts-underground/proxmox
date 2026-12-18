#!/usr/bin/env bash
# Cold generated hooks use real release selection, publication and pending state.
# Model packages, GitHub and systemd; execute the published probe with PHP CGI.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/addon-release.sh"

app=rss-bridge
script_type=lxc
release_mode=tarball
release_asset=unused-source-archive
variants=(fresh selected pinned no-update checker download build syntax publication activate
  nginx-config fpm-config inactive cleanup combined marker repair malformed
  auth-basic auth-token auth-both maintenance blank-basic invalid-basic invalid-ini
  wrong-status wrong-body duplicate missing-site missing-composer invalid-custom-php unreadable-override
  maintenance-string1 maintenance-string0)
hook_paths=(/app app /config config /var/lib/rss-bridge state-data /run/php run-php
  /usr/bin/composer usr/bin/composer)

runtime_hooks_variant() {
  case "$variant" in
    checker | download | build | publication | activate | nginx-config | fpm-config | inactive | cleanup | combined | marker | invalid-custom-php | unreadable-override) fault=$variant ;;
  esac
}

runtime_hooks_expected() {
  case "$variant" in
    checker) expected=17 ;;
    download) expected=250 ;;
    build | combined) expected=52 ;;
    publication) expected=252 ;;
    activate) expected=53 ;;
    cleanup) expected=54 ;;
    marker) expected=55 ;;
    syntax | malformed | blank-basic | invalid-basic | invalid-ini | wrong-status | wrong-body | missing-site | missing-composer) expected=1 ;;
    nginx-config | fpm-config) expected=57 ;;
    inactive) expected=3 ;;
    duplicate) expected=65 ;;
    invalid-custom-php) expected=255 ;;
    unreadable-override) expected=13 ;;
  esac
}

rss_bridge_model_readability() {
  [[ $# == 6 && "$1 $2 $3 $4 $5" == '-u rss-bridge -- test -r' ]] || return 66
  printf '%s\n' "$6" >> "$c/override-reads"
  if [[ ${APP_FAULT:-none} == unreadable-override && "$6" == "$c/config/whitelist.txt" ]]; then return 13; fi
  test -r "$6"
}

runtime_hooks_model() {
  addon_release_model
  curl() {
    if [[ "$APP_FAULT" != checker && " $* " == *'/releases/tags/2.0.0 '* ]]; then
      printf '%s\n' 'https://api.github.com/repos/RSS-Bridge/rss-bridge/releases/tags/2.0.0' >> "$c/requests"
      printf 404
      return 22
    fi
    addon_release_curl "$@"
  }
  curl_download() {
    if [[ "$APP_FAULT" == download ]]; then
      printf '%s\n' "$2" >> "$c/downloads"
      return 22
    fi
    addon_release_download "$@"
  }
  apt() {
    printf '%s\n' "$*" >> "$c/packages"
    if [[ " $* " == *' composer '* ]]; then
      touch "$c/usr/bin/composer"
      chmod 0755 "$c/usr/bin/composer"
    fi
  }
  getent() {
    [[ "$*" != 'passwd rss-bridge' || -s "$c/account" ]]
  }
  useradd() { printf '%s\n' "$*" > "$c/account"; }
  runuser() { rss_bridge_model_readability "$@"; }
  install() {
    local -a args=("$@")
    local i
    for ((i = 1; i < ${#args[@]}; i++)); do
      if [[ ${args[i]} == rss-bridge && ${args[i - 1]} =~ ^-(o|g)$ ]]; then args[i]=105; fi
    done
    command install "${args[@]}"
  }
  php8.4() {
    if [[ "$1" == "$c/usr/bin/composer" && -x "$1" ]]; then
      printf '%s\n' "${*:2}" >> "$c/composer"
      case "$APP_FAULT:$2" in build:install | combined:install) return 52 ;; esac
    else
      command php "$@"
    fi
  }
  php-fpm8.4() {
    printf 'php-fpm %s\n' "$*" >> "$c/config-tests"
    [[ "$APP_FAULT" != fpm-config ]] || return 57
  }
  nginx() {
    printf 'nginx %s\n' "$*" >> "$c/config-tests"
    [[ "$APP_FAULT" != nginx-config ]] || return 57
  }
  cp() {
    if [[ "$APP_FAULT" == publication && ${!#} == "$c/app/" && "$*" == *'/deploy-source.'* ]]; then
      return 42
    fi
    command cp "$@"
  }
  mv() {
    if [[ "$APP_FAULT" == marker && ${!#} == "$c/home/.rss-bridge" ]]; then return 55; fi
    command mv "$@"
  }
  rm() {
    if [[ "$APP_FAULT" =~ ^(cleanup|combined)$ && $# == 3 && "$1 $2" == '-rf --' &&
      "$3" =~ ^/opt/rss-bridge-stage/release\.[^/]+$ ]]; then return 54; fi
    command rm "$@"
  }
  systemctl() {
    case "$1" in
      restart)
        printf '%s\n' "$*" >> "$c/activation"
        if [[ "$APP_FAULT" == activate ]]; then return 53; fi
        printf '%s\n' "$(< "$HOME/.rss-bridge")" >> "$c/marker-at-restart"
        rm -f -- "$c/probe-inactive"
        ;;
      is-active)
        [[ "$*" == 'is-active --quiet nginx' || "$*" == 'is-active --quiet php8.4-fpm' ]] || return 66
        printf '%s\n' "${!#}" >> "$c/active-checks"
        if [[ "$APP_FAULT" == inactive && "${!#}" == nginx ]]; then return 3; fi
        ;;
      enable) printf '%s\n' "$*" >> "$c/activation" ;;
      *) return 66 ;;
    esac
  }
}

rss_bridge_fixture_release() {
  local payload=$c/payload
  mkdir -p "$payload/"{lib,actions,static,bridges,formats,cache}
  printf '<?php echo "new code";\n' > "$payload/index.php"
  cat > "$payload/config.default.ini.php" << 'INI'
[system]
timezone = "UTC"
enable_maintenance_mode = false
[authentication]
enable = false
username = ""
password = ""
token = ""
[FileCache]
path = ""
[SQLiteCache]
file = "cache.sqlite"
INI
  # Only the upstream dependency boundary is modeled. PHP's actual config
  # reading, Request construction, exception handling, probe JSON and CGI
  # output are exercised; live upstream middleware is the native CT gate.
  cat > "$payload/lib/bootstrap.php" << 'PHP'
<?php
class Configuration {
    public static array $data = [];
    public static function getVersion(): string { return '2.0.0'; }
    public static function getConfig($section, $key) { return self::$data[$section][$key]; }
}
class Request {
    public static function fromGlobals(): self { return new self($_GET, $_SERVER); }
    public function __construct(public array $get, public array $server) {}
}
class Response {
    public function __construct(private int $code, private string $body = '') {}
    public function getCode(): int { return $this->code; }
    public function getBody(): string { return $this->body; }
}
class RssBridge {
    public function __construct($container) {}
    public function main(Request $request): Response {
        $auth = Configuration::$data['authentication'];
        if ($auth['enable'] && (($request->server['PHP_AUTH_USER'] ?? null) !== $auth['username']
            || ($request->server['PHP_AUTH_PW'] ?? null) !== $auth['password'])) {
            return new Response(401);
        }
        if (Configuration::getConfig('system', 'enable_maintenance_mode')) {
            return new Response(getenv('PROBE_FAULT') === 'wrong-status' ? 200 : 503);
        }
        if ($auth['token'] && ($request->get['token'] ?? null) !== $auth['token']) {
            return new Response(401);
        }
        if (($request->get['action'] ?? null) !== 'health') {
            return new Response(400);
        }
        return new Response(200, getenv('PROBE_FAULT') === 'wrong-body'
            ? '{"code":200,"message":"unexpected"}' : '{"code":200,"message":"all is good"}');
    }
}
PHP
  cat > "$payload/lib/config.php" << 'PHP'
<?php
$base = parse_ini_file(__DIR__ . '/../config.default.ini.php', true, INI_SCANNER_TYPED);
$custom = parse_ini_file(__DIR__ . '/../config.ini.php', true, INI_SCANNER_TYPED);
Configuration::$data = array_replace_recursive($base, $custom);
$env = getenv('RSSBRIDGE_system_ENABLE_MAINTENANCE_MODE');
if ($env !== false) {
    if ($env === 'true' || $env === 'false') {
        $env = filter_var($env, FILTER_VALIDATE_BOOLEAN);
    }
    Configuration::$data['system']['enable_maintenance_mode'] = $env;
}
PHP
  printf '<?php return [];\n' > "$payload/lib/dependencies.php"
}

rss_bridge_fixture_cgi() {
  {
    printf '#!/usr/bin/env bash\nset -euo pipefail\nc=%q\n' "$c"
    cat << 'CGI'
[[ $# == 3 && "$1 $2" == '-bind -connect' && "$3" == "$c/run-php/rss-bridge.sock" ]]
[[ "$REQUEST_METHOD" == GET && "$SCRIPT_FILENAME" == /usr/local/lib/rss-bridge/probe.php ]]
[[ ! -v QUERY_STRING && ! -v HTTP_AUTHORIZATION && ! -v PHP_AUTH_PW ]]
printf 'probe\n' >> "$c/probes"
if [[ -e "$c/probe-inactive" ]]; then exit 56; fi
fault=$(< "$c/probe-fault")
if [[ "$fault" == malformed ]]; then
  printf 'Status: 500 Denied\r\nContent-Type: application/json\r\n\r\n{"app":"RSS-Bridge","version":"2.0.0","status":200,"mode":"healthy"}\n'
  exit
fi
export REDIRECT_STATUS=200 PROBE_FAULT="$fault" TMPDIR="$c/tmp"
if [[ -s "$c/maintenance-env" ]]; then
  export RSSBRIDGE_system_ENABLE_MAINTENANCE_MODE="$(< "$c/maintenance-env")"
fi
exec php-cgi -d cgi.force_redirect=0 -d display_errors=0 -d log_errors=0
CGI
  } > "$c/local/bin/cgi-fcgi"
  chmod 0755 "$c/local/bin/cgi-fcgi"
}

runtime_hooks_setup() {
  local installed=1.0.0 operator_dir="$c/config/overrides with spaces"
  mkdir -p "$c/"{run-php,app,config,state-data/tmp,cache/rss-bridge,local/lib/rss-bridge,opt/rss-bridge-stage,usr/bin} \
    "$c/etc/"{nginx/sites-enabled,nginx/sites-available,php/8.4/fpm/pool.d}
  touch "$c/"{requests,downloads,packages,composer,config-tests,activation,marker-at-restart,active-checks,probes,probe-fault,maintenance-env,override-reads}
  rss_bridge_fixture_release
  rss_bridge_fixture_cgi
  [[ "$role" == update ]] || return 0

  cp -a "$c/payload/." "$c/app/"
  printf '<?php echo "old code";\n' > "$c/app/index.php"
  printf 'custom port 8081\n' > "$c/etc/nginx/sites-enabled/rss-bridge"
  printf 'operator pool config\n' > "$c/etc/php/8.4/fpm/pool.d/rss-bridge.conf"
  touch "$c/usr/bin/composer"
  chmod 0755 "$c/usr/bin/composer"
  printf 'existing account\n' > "$c/account"
  mkdir -p "$operator_dir" "$c/config/cache"
  cp "$c/payload/config.default.ini.php" "$c/config/config.ini.php"
  chmod 0640 "$c/config/config.ini.php"
  printf 'XPATH\n' > "$c/config/whitelist.txt"
  touch "$c/config/DEBUG"
  printf '<?php // custom bridge\n' > "$operator_dir/CustomBridge.php"
  printf '<?php // custom format\n' > "$operator_dir/CustomFormat.php"
  printf '<?php // skipped basename\n' > "$operator_dir/Skipped Bridge.php"
  printf 'do not project this cache file\n' > "$c/config/cache/CacheBridge.php"
  printf 'saved-cache\n' > "$c/cache/rss-bridge/persisted"
  mkdir "$c/external/cache with spaces"
  printf 'operator-cache\n' > "$c/external/cache with spaces/persisted"
  sed -i "s|^path = .*|path = \"$c/external/cache with spaces\"|" "$c/config/config.ini.php"
  ln -s "$c/config/config.ini.php" "$c/app/config.ini.php"
  # The previously installed probe is generated from the actual recipe.
  (
    curl() { :; }
    source "$ROOT/scripts/lxc/rss-bridge.sh"
    source /dev/stdin <<< "$var_lxc_rss_bridge_recipe"
    rss_bridge_write_probe "$c/local/lib/rss-bridge/probe.php"
  )
  sed -i "s|/app/lib/|$c/app/lib/|g" "$c/local/lib/rss-bridge/probe.php"
  if [[ "$variant" == pinned ]]; then printf 'var_lxc_rss_bridge_release=v2.0.0\n' > "$c/context.sh"; fi
  case "$variant" in
    no-update | repair | auth-basic | auth-token | auth-both | maintenance | malformed | maintenance-string1 | maintenance-string0) installed=2.0.0 ;;
  esac
  case "$variant" in
    repair) touch "$c/probe-inactive" ;;
    malformed | wrong-body | wrong-status) printf '%s\n' "$variant" > "$c/probe-fault" ;;
    maintenance) echo true > "$c/maintenance-env" ;;
    maintenance-string1) printf '1\n' > "$c/maintenance-env" ;;
    maintenance-string0) printf '0\n' > "$c/maintenance-env" ;;
    duplicate) cp "$operator_dir/CustomBridge.php" "$c/config/CustomBridge.php" ;;
    syntax) printf '<?php unexpected syntax error\n' > "$c/payload/broken.php" ;;
    missing-site) mv "$c/etc/nginx/sites-enabled/rss-bridge" "$c/missing-site" ;;
    missing-composer) chmod 0644 "$c/usr/bin/composer" ;;
    invalid-custom-php)
      printf '<?php echo ; /* fixture-private-token */\n' > "$operator_dir/BrokenBridge.php"
      sha256sum "$operator_dir/BrokenBridge.php" > "$c/broken-before"
      ;;
  esac
  case "$variant" in
    invalid-custom-php | unreadable-override) tar --sort=name -cf - -C "$c" app | sha256sum > "$c/app-before" ;;
  esac
  case "$variant" in
    auth-basic | auth-both | blank-basic | invalid-basic | wrong-status)
      sed -i '/^enable = false/c\enable = true' "$c/config/config.ini.php"
      sed -i '/^username = ""/c\username = "fixture-user"' "$c/config/config.ini.php"
      ;;
  esac
  case "$variant" in
    auth-basic | auth-both | wrong-status)
      sed -i '/^password = ""/c\password = "fixture-private-password"' "$c/config/config.ini.php"
      ;;
    invalid-basic) sed -i '/^password = ""/c\password = false' "$c/config/config.ini.php" ;;
    invalid-ini) printf '\n[unterminated\n' >> "$c/config/config.ini.php" ;;
  esac
  case "$variant" in
    auth-token | auth-both) sed -i '/^token = ""/c\token = "fixture-private-token"' "$c/config/config.ini.php" ;;
    wrong-status) echo true > "$c/maintenance-env" ;;
  esac
  printf '%s\n' "$installed" > "$c/home/.rss-bridge"
  printf '%s\n' "$installed" > "$c/initial-marker"
  rss_bridge_saved_state > "$c/before"
}

rss_bridge_saved_state() {
  local path
  for path in "$c/config/config.ini.php" "$c/config/whitelist.txt" "$c/config/DEBUG" \
    "$c/config/overrides with spaces/"{CustomBridge.php,CustomFormat.php} "$c/config/cache/CacheBridge.php" \
    "$c/cache/rss-bridge/persisted" "$c/external/cache with spaces/persisted" \
    "$c/etc/"{nginx/sites-enabled/rss-bridge,php/8.4/fpm/pool.d/rss-bridge.conf}; do
    if [[ -f "$path" ]]; then
      stat -c '%u:%g:%a:%i' "$path"
      sha256sum "$path"
    else
      printf 'absent %s\n' "$path"
    fi
  done
}

rss_bridge_assert_deployed() {
  local -a validations=('nginx -t' 'php-fpm -t')
  if [[ "$variant" == repair ]]; then validations+=("${validations[@]}"); fi
  check "$(< "$c/app/index.php")" '<?php echo "new code";' "$app/$variant published release bytes"
  check "$(< "$c/home/.rss-bridge")" 2.0.0 "$app/$variant live marker after verification"
  check "$(readlink "$c/app/cache")" /var/cache/rss-bridge "$app/$variant links the persistent cache"
  check "$(readlink "$c/app/config.ini.php")" "$c/config/config.ini.php" "$app/$variant links native configuration"
  check "$(stat -c '%u:%g:%a' "$c/local/lib/rss-bridge/probe.php")" 0:105:640 "$app/$variant publishes a private root-owned probe"
  check "$(wc -l < "$c/active-checks")" "${#validations[@]}" "$app/$variant checks both intended services"
  check "$(cat "$c/config-tests")" "$(printf '%s\n' "${validations[@]}")" "$app/$variant validates both configurations"
}

rss_bridge_assert_maintenance_env() {
  local status=$1 result_mode=$2 message=$3 response body
  check "$(cat "$c/activation" "$c/downloads" "$c/composer")" '' "$app/$variant does not redeploy or restart"
  check "$(cat "$c/config-tests")" $'nginx -t\nphp-fpm -t' "$app/$variant only validates service configurations"
  check "$(cat "$c/probes")" probe "$app/$variant reads the configured native handler"
  check "$(grep -cF "$message" "$c/output" || true)" 1 "$app/$variant reports $result_mode"
  response=$(env -i PATH="$PATH" TMPDIR="$c/tmp" REQUEST_METHOD=GET REDIRECT_STATUS=200 \
    SCRIPT_FILENAME="$c/local/lib/rss-bridge/probe.php" RSSBRIDGE_system_ENABLE_MAINTENANCE_MODE="$(< "$c/maintenance-env")" \
    php-cgi -d cgi.force_redirect=0 -d display_errors=0 -d log_errors=0)
  body=${response#*$'\r\n\r\n'}
  check "$(jq -ces 'if length == 1 then .[0] else empty end' <<< "$body" || true)" \
    "{\"app\":\"RSS-Bridge\",\"version\":\"2.0.0\",\"status\":$status,\"mode\":\"$result_mode\"}" "$app/$variant direct probe result"
  check "$(grep -ci '^Status:' <<< "$response" || true)" 0 "$app/$variant direct probe has no CGI error (${response%%$'\r\n'*})"
}

runtime_hooks_assert() {
  local marker stages code
  case "$variant" in
    fresh)
      rss_bridge_assert_deployed
      check "$(head -n 1 "$c/packages")" \
        'install -y php8.4-cli php8.4-fpm php8.4-curl php8.4-mbstring php8.4-xml php8.4-sqlite3 php8.4-opcache' \
        'fresh Debian PHP runtime and extension package dependencies'
      check "$(tail -n +2 "$c/packages")" 'install -y nginx libfcgi-bin jq composer' 'fresh Nginx, FastCGI, jq and Composer package dependencies'
      check "$(cat "$c/composer")" $'install --no-dev --optimize-autoloader --no-interaction\ncheck-platform-reqs --no-dev' 'fresh packaged Composer uses selected PHP for production and platform checks'
      check "$(cat "$c/account")" "--system --user-group --home-dir $c/state-data --shell /usr/sbin/nologin rss-bridge" 'fresh non-login service account'
      check "$(stat -c '%u:%g:%a' "$c/config" "$c/config/config.ini.php" "$c/app" "$c/cache/rss-bridge" "$c/state-data/tmp")" \
        $'0:105:750\n0:105:640\n0:0:755\n105:105:750\n105:105:750' 'fresh service and data permissions'
      check "$(grep -E '^(path|file) = ' "$c/config/config.ini.php")" \
        $'path = "/var/cache/rss-bridge"\nfile = "/var/cache/rss-bridge/cache.sqlite"' 'fresh cache defaults'
      check "$(cat "$c/activation")" $'enable -q php8.4-fpm nginx\nrestart nginx\nrestart php8.4-fpm' 'fresh activation'
      check "$(grep -c 'SCRIPT_FILENAME.*index.php;' "$c/etc/nginx/sites-available/rss-bridge")" 1 'single fixed public PHP entry'
      return
      ;;
  esac
  check "$(rss_bridge_saved_state)" "$(< "$c/before")" "$app/$variant preserves operator file bytes, mode, owner and inode"
  stages=$(find "$c/opt/rss-bridge-stage" -mindepth 1 -maxdepth 1 | wc -l)
  if [[ "$variant" =~ ^(cleanup|combined)$ ]]; then
    check "$stages" 1 "$app/$variant keeps only the unretired owned stage"
  else
    check "$stages" 0 "$app/$variant retires its exact stage"
  fi
  if grep -Eqs 'fixture-private-(token|password)' "$c/output" "$c/errors.log" "$c/build.log"; then
    check exposed private "$app/$variant emits no auth material"
  else
    check private private "$app/$variant emits no auth material"
  fi
  case "$variant" in
    selected | pinned | repair)
      rss_bridge_assert_deployed
      check "$(cat "$c/marker-at-restart")" "$(< "$c/initial-marker")" "$app/$variant does not claim the release before restart"
      check "$(cat "$c/activation")" 'restart php8.4-fpm' "$app/$variant only restarts FPM"
      check "$(cat "$c/downloads")" \
        'https://github.com/RSS-Bridge/rss-bridge/archive/refs/tags/v2.0.0.tar.gz' "$app/$variant deploys the exact selected tag"
      check "$(grep -c '/releases/latest$' "$c/requests" || true)" \
        "$([[ "$variant" == pinned ]] && printf 0 || printf 1)" "$app/$variant never follows moving latest"
      check "$(readlink "$c/app/bridges/CustomBridge.php")" "$c/config/overrides with spaces/CustomBridge.php" 'projects the custom bridge'
      check "$(readlink "$c/app/formats/CustomFormat.php")" "$c/config/overrides with spaces/CustomFormat.php" 'projects the custom format'
      check "$(find "$c/app/bridges" -maxdepth 1 -type l -printf '%f\n')" CustomBridge.php 'ignores space basenames and cache contents'
      check "$(readlink "$c/app/DEBUG")" "$c/config/DEBUG" 'projects DEBUG'
      check "$(readlink "$c/app/whitelist.txt")" "$c/config/whitelist.txt" 'projects the whitelist'
      check "$(cat "$c/composer")" $'install --no-dev --optimize-autoloader --no-interaction\ncheck-platform-reqs --no-dev' 'Composer production dependencies and native platform'
      ;;
    no-update | auth-basic | auth-token | auth-both | maintenance)
      check "$(cat "$c/activation" "$c/downloads")" '' "$app/$variant does not redeploy or restart"
      check "$(cat "$c/probes")" probe "$app/$variant reads the configured native handler"
      if [[ "$variant" == maintenance ]]; then
        check "$(grep -c 'maintenance mode retained' "$c/output" || true)" 1 'maintenance is retained and reported'
      fi
      ;;
    maintenance-string1)
      rss_bridge_assert_maintenance_env 503 maintenance 'maintenance mode retained'
      ;;
    maintenance-string0)
      rss_bridge_assert_maintenance_env 200 healthy 'Verified RSS-Bridge native handler'
      ;;
    missing-composer)
      check "$(cat "$c/requests" "$c/downloads" "$c/activation")" '' "$app/$variant refuses before release selection or activation"
      check "$(< "$c/home/.rss-bridge")" "$(< "$c/initial-marker")" "$app/$variant keeps the live marker"
      check "$(< "$c/app/index.php")" '<?php echo "old code";' "$app/$variant keeps live code"
      ;;
    invalid-custom-php | unreadable-override)
      check "$(tar --sort=name -cf - -C "$c" app | sha256sum)" "$(< "$c/app-before")" "$app/$variant preserves the live app tree"
      check "$(< "$c/home/.rss-bridge")" "$(< "$c/initial-marker")" "$app/$variant keeps the live marker"
      check "$(cat "$c/activation" "$c/config-tests" "$c/probes")" '' "$app/$variant leaves service state untouched"
      if [[ "$variant" == invalid-custom-php ]]; then
        check "$(sha256sum "$c/config/overrides with spaces/BrokenBridge.php")" "$(< "$c/broken-before")" "$app/$variant preserves rejected PHP bytes"
      else
        check "$(grep -Fxc "$c/config/whitelist.txt" "$c/override-reads")" 1 "$app/$variant checks the original non-PHP operand"
      fi
      ;;
    *)
      marker=$(< "$c/initial-marker")
      code='<?php echo "old code";'
      case "$variant" in
        cleanup)
          marker=2.0.0
          code='<?php echo "new code";'
          ;;
        activate | nginx-config | fpm-config | inactive | marker | malformed | blank-basic | invalid-basic | invalid-ini | wrong-body | wrong-status)
          code='<?php echo "new code";'
          ;;
      esac
      check "$(< "$c/home/.rss-bridge")" "$marker" "$app/$variant keeps the truthful marker"
      check "$(< "$c/app/index.php")" "$code" "$app/$variant preserves code appropriate to its failure phase"
      ;;
  esac
}

runtime_hooks_retry_needed() {
  if [[ "$fault" == invalid-custom-php ]]; then
    rm -- "$c/config/overrides with spaces/BrokenBridge.php"
  fi
  case "$fault" in
    download | build | publication | activate | marker | invalid-custom-php | unreadable-override)
      sha256sum "$c/local/sbin/update" > "$c/frozen"
      mv "$c/requests" "$c/initial-requests"
      : > "$c/requests"
      return 0
      ;;
  esac
  return 1
}

runtime_hooks_retry_assert() {
  check "$(sha256sum "$c/local/sbin/update")" "$(< "$c/frozen")" "$app/$variant runs the identical frozen updater"
  check "$(rss_bridge_saved_state)" "$(< "$c/before")" "$app/$variant retry preserves persistent state"
  check "$(< "$c/home/.rss-bridge")" 2.0.0 "$app/$variant retry publishes the verified marker"
  check "$(< "$c/app/index.php")" '<?php echo "new code";' "$app/$variant retry deploys the consumer"
}

rss_bridge_direct_override() (
  local APP_FAULT=$1 var_lxc_rss_bridge_recipe
  curl() { :; }
  source "$ROOT/scripts/lxc/rss-bridge.sh"
  source /dev/stdin <<< "$var_lxc_rss_bridge_recipe"
  runuser() { rss_bridge_model_readability "$@"; }
  php8.4() { command php "$@"; }
  rss_bridge_validate_override "$c/stage" "$c/config/$2"
)

runtime_hooks_more_cases() {
  local c="$work/override-validation" rc=0
  mkdir -p "$c/config" "$c/stage"
  printf '<?php return 1;\n' > "$c/config/ValidBridge.php"
  printf '<?php echo ;\n' > "$c/config/InvalidFormat.php"
  printf '<?php echo ;\n' > "$c/config/config.ini.php"
  printf '<?php echo ;\n' > "$c/config/whitelist.txt"
  printf '<?php echo ;\n' > "$c/config/DEBUG"
  : > "$c/override-reads"
  rss_bridge_direct_override none ValidBridge.php || rc=$?
  check "$rc" 0 'direct override validation accepts readable valid PHP'
  rc=0
  rss_bridge_direct_override none InvalidFormat.php || rc=$?
  check "$rc" 255 'direct override validation rejects invalid format PHP'
  rc=0
  rss_bridge_direct_override none config.ini.php || rc=$?
  check "$rc" 255 'direct override validation rejects invalid config PHP'
  rc=0
  rss_bridge_direct_override none whitelist.txt || rc=$?
  check "$rc" 0 'direct override validation does not lint whitelist text'
  rc=0
  rss_bridge_direct_override none DEBUG || rc=$?
  check "$rc" 0 'direct override validation does not lint DEBUG'
  rc=0
  rss_bridge_direct_override unreadable-override whitelist.txt || rc=$?
  check "$rc" 13 'direct override validation returns service-user read failure'
}

if [[ "${RUNTIME_HOOKS_MODELS_ONLY:-0}" != 1 ]]; then
  command -v php > /dev/null && command -v php-cgi > /dev/null || {
    printf 'RSS-Bridge cold probe requires PHP CLI and CGI with curl support\n' >&2
    exit 1
  }
fi
runtime_hooks_main "$@"
