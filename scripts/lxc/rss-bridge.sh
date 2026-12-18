#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2021-2026 community-scripts ORG
# Author: MickLesk (CanbiZ)
# Author: Alex Indigo (alexindigo)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://rss-bridge.org/

APP="RSS-Bridge"
var_tags="${var_tags:-rss}"
var_cpu="${var_cpu:-1}"
var_ram="${var_ram:-512}"
var_disk="${var_disk:-4}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"
var_lxc_rss_bridge_php="${var_lxc_rss_bridge_php:-8.4}"
var_lxc_rss_bridge_release="${var_lxc_rss_bridge_release:-latest}"

# Only the install/update hooks and var_lxc_* context enter the cold bundles.
var_lxc_rss_bridge_recipe=$(
  cat << 'RECIPE'
# shellcheck disable=SC2154 # Framework and bundle context.
rss_bridge_write_probe() {
  cat > "$1" << 'PHP'
<?php
declare(strict_types=1);

function rss_bridge_local_request(): Request
{
    $_GET = ['action' => 'health'];
    $_SERVER['REQUEST_METHOD'] = 'GET';
    unset($_SERVER['PHP_AUTH_USER'], $_SERVER['PHP_AUTH_PW']);
    if (Configuration::getConfig('authentication', 'enable')) {
        $username = Configuration::getConfig('authentication', 'username');
        $password = Configuration::getConfig('authentication', 'password');
        if (!is_string($username) || !is_string($password) || $password === '') {
            throw new RuntimeException('Invalid Basic authentication configuration');
        }
        $_SERVER['PHP_AUTH_USER'] = $username;
        $_SERVER['PHP_AUTH_PW'] = $password;
    }
    $token = Configuration::getConfig('authentication', 'token');
    if ($token) {
        $_GET['token'] = $token;
    }
    return Request::fromGlobals();
}

function rss_bridge_local_result(Response $response, bool $maintenance): array
{
    $status = $response->getCode();
    if ($maintenance) {
        if ($status !== 503) {
            throw new RuntimeException('Unexpected maintenance response');
        }
    } elseif ($status !== 200
        || json_decode($response->getBody(), true, 512, JSON_THROW_ON_ERROR)
            !== ['code' => 200, 'message' => 'all is good']
    ) {
        throw new RuntimeException('Unexpected health response');
    }
    return [
        'app' => 'RSS-Bridge',
        'version' => Configuration::getVersion(),
        'status' => $status,
        'mode' => $maintenance ? 'maintenance' : 'healthy',
    ];
}

function rss_bridge_local_probe(): void
{
    // Discard upstream output, even if its configuration loader exits early.
    ob_start(static function (): string { return ''; });
    set_error_handler(static function (int $level): bool {
        if ((error_reporting() & $level) !== 0) {
            throw new RuntimeException('Native probe error');
        }
        return true;
    });
    try {
        if (!extension_loaded('curl')) {
            throw new RuntimeException('Missing curl extension');
        }
        require '/app/lib/bootstrap.php';
        require '/app/lib/config.php';
        $container = require '/app/lib/dependencies.php';
        date_default_timezone_set(Configuration::getConfig('system', 'timezone'));
        $response = (new RssBridge($container))->main(rss_bridge_local_request());
        $result = json_encode(rss_bridge_local_result(
            $response,
            (bool) Configuration::getConfig('system', 'enable_maintenance_mode')
        ), JSON_THROW_ON_ERROR);
    } catch (Throwable $error) {
        http_response_code(500);
        return;
    } finally {
        restore_error_handler();
        ob_end_clean();
    }
    header('Content-Type: application/json');
    echo $result, "\n";
}

rss_bridge_local_probe();
PHP
}

rss_bridge_publish_file() {
  local source=$1 destination=$2 mode=$3 group=$4 temp rc=0
  temp=$(mktemp "${destination}.XXXXXX") || return "$?"
  install -o root -g "$group" -m "$mode" -- "$source" "$temp" || rc=$?
  if ((rc == 0)); then mv -fT -- "$temp" "$destination" || rc=$?; fi
  if ((rc != 0)); then
    rm -f -- "$temp" || msg_error "Could not remove incomplete RSS-Bridge publication"
  fi
  return "$rc"
}

rss_bridge_validate_override() {
  local stage=$1 file=$2
  {
    runuser -u rss-bridge -- test -r "$file" || return "$?"
    case "$file" in
      *.php) "php$var_lxc_rss_bridge_php" -l "$file" ;;
    esac
  } >> "$stage/build.log" 2>&1
}

rss_bridge_project_config() {
  local stage=$1 app_tree=$1/app file name destination
  local -A seen=()
  find /config -path /config/cache -prune -o -type f -print0 > "$stage/config-inputs" || return "$?"
  while IFS= read -r -d '' file; do
    name=${file##*/}
    # Docker ignores spaces in the basename; parent directory names are data.
    [[ "$name" != *' '* ]] || continue
    case "$name" in
      *Bridge.php) destination="bridges/$name" ;;
      *Format.php) destination="formats/$name" ;;
      config.ini.php | whitelist.txt | DEBUG) destination="$name" ;;
      *) continue ;;
    esac
    if [[ ${seen["$destination"]+present} ]]; then
      msg_error "Duplicate RSS-Bridge override: $destination"
      return 65
    fi
    seen["$destination"]=1
    rss_bridge_validate_override "$stage" "$file" || {
      local rc=$?
      msg_error "Could not read or validate an RSS-Bridge override"
      return "$rc"
    }
    ln -sfnT -- "$file" "$app_tree/$destination" || return "$?"
  done < "$stage/config-inputs"
  [[ -L "$app_tree/config.ini.php" ]] || return 65
  _deploy_remove_owned_trees "$app_tree/cache" || return "$?"
  ln -sT -- /var/cache/rss-bridge "$app_tree/cache"
}

rss_bridge_configure_fresh() {
  local stage=$1 version=$var_lxc_rss_bridge_php
  sed -e '/^\[FileCache\]/,/^\[/ s|^path = ""$|path = "/var/cache/rss-bridge"|' \
    -e '/^\[SQLiteCache\]/,/^\[/ s|^file = "cache.sqlite"$|file = "/var/cache/rss-bridge/cache.sqlite"|' \
    "$stage/app/config.default.ini.php" > "$stage/config.ini.php" || return "$?"
  if [[ ! -e /config/config.ini.php && ! -L /config/config.ini.php ]]; then
    rss_bridge_publish_file "$stage/config.ini.php" /config/config.ini.php 0640 rss-bridge || return "$?"
  fi
  cat > "/etc/php/$version/fpm/pool.d/rss-bridge.conf" << 'POOL' || return "$?"
[rss-bridge]
user = rss-bridge
group = rss-bridge
listen = /run/php/rss-bridge.sock
listen.owner = www-data
listen.group = www-data
listen.mode = 0660
pm = ondemand
pm.max_children = 4
pm.max_requests = 500
env[TMPDIR] = /var/lib/rss-bridge/tmp
php_admin_value[sys_temp_dir] = /var/lib/rss-bridge/tmp
php_admin_flag[display_errors] = off
POOL
  cat > /etc/nginx/sites-available/rss-bridge << 'NGINX' || return "$?"
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    server_name _;

    location ^~ /static/ {
        alias /app/static/;
        disable_symlinks on;
    }

    location = / {
        include fastcgi_params;
        fastcgi_index index.php;
        fastcgi_param SCRIPT_FILENAME /app/index.php;
        fastcgi_read_timeout 45s;
        fastcgi_pass unix:/run/php/rss-bridge.sock;
    }

    location / {
        return 404;
    }
}
NGINX
  ln -sT -- /etc/nginx/sites-available/rss-bridge /etc/nginx/sites-enabled/rss-bridge || return "$?"
  rm -f -- /etc/nginx/sites-enabled/default
}

rss_bridge_build_release() {
  local stage=$1 php="php$var_lxc_rss_bridge_php" app_tree=$1/app
  (
    cd -- "$app_tree" || return "$?"
    export COMPOSER_ALLOW_SUPERUSER=1 COMPOSER_HOME="$stage/composer" TMPDIR="$stage"
    "$php" /usr/bin/composer install --no-dev --optimize-autoloader --no-interaction || return "$?"
    "$php" /usr/bin/composer check-platform-reqs --no-dev || return "$?"
    find . -type f -name '*.php' -exec "$php" -l {} +
  ) > "$stage/build.log" 2>&1
}

rss_bridge_validate_services() {
  $STD nginx -t || return "$?"
  $STD "php-fpm$var_lxc_rss_bridge_php" -t
}

rss_bridge_probe_result() {
  local version=$1 line status='' content_type='' body=no
  while IFS= read -r line; do
    line=${line%$'\r'}
    case "${line,,}" in
      '')
        body=yes
        break
        ;;
      status:\ *)
        [[ -z "$status" ]] || return 1
        status=${line#*: }
        ;;
      content-type:\ *)
        [[ -z "$content_type" ]] || return 1
        content_type=${line,,}
        ;;
    esac
  done
  [[ "$body" == yes && "$content_type" == 'content-type: application/json' ]] || return 1
  [[ -z "$status" || "$status" == 200 || "$status" == '200 '* ]] || return 1
  jq -ers --arg version "$version" '
    if length != 1 then empty
    elif .[0] == {app:"RSS-Bridge", version:$version, status:200, mode:"healthy"} then "healthy"
    elif .[0] == {app:"RSS-Bridge", version:$version, status:503, mode:"maintenance"} then "maintenance"
    else empty end
  '
}

rss_bridge_observe() {
  local scratch=$1 version=$2 mode
  systemctl is-active --quiet "php$var_lxc_rss_bridge_php-fpm" || return "$?"
  systemctl is-active --quiet nginx || return "$?"
  env -i PATH="$PATH" REQUEST_METHOD=GET SCRIPT_FILENAME=/usr/local/lib/rss-bridge/probe.php \
    timeout -k 2s 10s cgi-fcgi -bind -connect /run/php/rss-bridge.sock \
    </dev/null > "$scratch/fcgi.out" 2> "$scratch/fcgi.err" || return "$?"
  mode=$(rss_bridge_probe_result "$version" < "$scratch/fcgi.out" 2>/dev/null) || return "$?"
  if [[ "$mode" == maintenance ]]; then
    msg_ok "RSS-Bridge configuration loaded; maintenance mode retained"
  else
    msg_ok "Verified RSS-Bridge native handler"
  fi
}

rss_bridge_admit_update() {
  if [[ ! -d /app || -L /app || ! -d /config || ! -f /config/config.ini.php ||
    ! -d /var/cache/rss-bridge || ! -d /var/lib/rss-bridge/tmp ||
    ! -d /opt/rss-bridge-stage || -L /opt/rss-bridge-stage || ! -d /usr/local/lib/rss-bridge ||
    ! -f /etc/nginx/sites-enabled/rss-bridge ||
    ! -f "/etc/php/$var_lxc_rss_bridge_php/fpm/pool.d/rss-bridge.conf" ||
    ! -x /usr/bin/composer ]] ||
    ! getent passwd rss-bridge >/dev/null ||
    ! command -v "php$var_lxc_rss_bridge_php" >/dev/null ||
    ! command -v "php-fpm$var_lxc_rss_bridge_php" >/dev/null; then
    msg_error "RSS-Bridge managed configuration or runtime is missing; restore the existing files before updating"
    return 1
  fi
}

rss_bridge_select_update() {
  local stage=$1 rc=0 current requested=$var_lxc_rss_bridge_release
  check_for_gh_release rss-bridge RSS-Bridge/rss-bridge "$requested" || rc=$?
  case "$rc" in
    0) [[ -n "$CHECK_UPDATE_RELEASE" ]] || return 250 ;;
    1)
      [[ -s "$HOME/.rss-bridge" ]] || return 250
      current=$(< "$HOME/.rss-bridge")
      if rss_bridge_validate_services && rss_bridge_observe "$stage" "$current"; then
        CHECK_UPDATE_RELEASE=''
        return 0
      fi
      msg_warn "RSS-Bridge native handler did not verify; attempting same-release repair"
      # The no-update contract does not expose the raw tag. Re-resolve the
      # installed marker (including the helper's v-prefix handling), not latest.
      UPDATE_FORCE=1 check_for_gh_release rss-bridge RSS-Bridge/rss-bridge "$current" || return "$?"
      [[ -n "$CHECK_UPDATE_RELEASE" ]] || return 250
      ;;
    *) return "$rc" ;;
  esac
}

rss_bridge_activate() {
  local role=$1 stage=$2 version=$3 fpm="php$var_lxc_rss_bridge_php-fpm"
  if [[ "$role" == install ]]; then
    systemctl enable -q "$fpm" nginx || return "$?"
    systemctl restart nginx || return "$?"
  else
    systemctl start nginx || return "$?"
  fi
  systemctl restart "$fpm" || return "$?"
  rss_bridge_observe "$stage" "$version"
}

rss_bridge_apply() {
  local role=$1 stage=$2 selected version rc
  if [[ "$role" == update ]]; then
    rss_bridge_select_update "$stage" || return "$?"
    [[ -n "$CHECK_UPDATE_RELEASE" ]] || return 0
  else
    UPDATE_FORCE=1 check_for_gh_release rss-bridge RSS-Bridge/rss-bridge "$var_lxc_rss_bridge_release" || return "$?"
  fi
  selected=$CHECK_UPDATE_RELEASE
  [[ -n "$selected" && "$selected" != latest ]] || return 250
  mkdir -m 0700 -- "$stage/home" || return "$?"
  HOME="$stage/home" fetch_and_deploy_gh_release rss-bridge RSS-Bridge/rss-bridge tarball "$selected" "$stage/app" || return "$?"
  [[ -s "$stage/home/.rss-bridge" ]] || return 250
  version=$(< "$stage/home/.rss-bridge")
  [[ "$version" == "$(_gh_version_from_tag "$selected")" ]] || return 250
  rss_bridge_build_release "$stage" || {
    rc=$?
    msg_error "Could not build or validate RSS-Bridge production PHP dependencies"
    return "$rc"
  }
  rss_bridge_write_probe "$stage/probe.php" || return "$?"
  $STD "php$var_lxc_rss_bridge_php" -l "$stage/probe.php" || return "$?"
  if [[ "$role" == install ]]; then rss_bridge_configure_fresh "$stage" || return "$?"; fi
  rss_bridge_project_config "$stage" || return "$?"
  rss_bridge_validate_services || return "$?"
  _deploy_replace_contents "$stage/app" /app 1 || return "$?"
  rss_bridge_publish_file "$stage/probe.php" /usr/local/lib/rss-bridge/probe.php 0640 rss-bridge || return "$?"
  rss_bridge_activate "$role" "$stage" "$version" || {
    rc=$?
    msg_error "RSS-Bridge native activation did not verify"
    return "$rc"
  }
  rss_bridge_publish_file "$stage/home/.rss-bridge" "$HOME/.rss-bridge" 0600 root
}

rss_bridge_deploy() {
  local role=$1 stage rc=0 cleanup=0
  stage=$(mktemp -d /opt/rss-bridge-stage/release.XXXXXX) || return "$?"
  rss_bridge_apply "$role" "$stage" || rc=$?
  _deploy_remove_owned_trees "$stage" || cleanup=$?
  if ((cleanup != 0)); then msg_error "Could not retire the private RSS-Bridge stage: $stage"; fi
  if ((rc != 0)); then return "$rc"; fi
  return "$cleanup"
}
RECIPE
)

function install_script() {
  [[ "$var_lxc_rss_bridge_php" =~ ^[0-9]+\.[0-9]+$ ]] || return 65
  # shellcheck disable=SC1091
  source /dev/stdin <<< "$var_lxc_rss_bridge_recipe" || return "$?"

  msg_info "Installing RSS-Bridge dependencies"
  $STD apt install -y \
    "php${var_lxc_rss_bridge_php}-cli" "php${var_lxc_rss_bridge_php}-fpm" \
    "php${var_lxc_rss_bridge_php}-curl" "php${var_lxc_rss_bridge_php}-mbstring" \
    "php${var_lxc_rss_bridge_php}-xml" "php${var_lxc_rss_bridge_php}-sqlite3" \
    "php${var_lxc_rss_bridge_php}-opcache" || return "$?"
  $STD apt install -y nginx libfcgi-bin jq composer || return "$?"
  if ! getent passwd rss-bridge > /dev/null; then
    useradd --system --user-group --home-dir /var/lib/rss-bridge --shell /usr/sbin/nologin rss-bridge || return "$?"
  fi
  install -d -o root -g root -m 0755 /app /var/lib/rss-bridge || return "$?"
  install -d -o root -g root -m 0700 /opt/rss-bridge-stage || return "$?"
  install -d -o root -g rss-bridge -m 0750 /config /usr/local/lib/rss-bridge || return "$?"
  install -d -o rss-bridge -g rss-bridge -m 0750 /var/cache/rss-bridge /var/lib/rss-bridge/tmp || return "$?"
  rss_bridge_deploy install
}

function post_install_script() {
  msg_ok "Completed successfully!\n"
  echo -e "${INFO}${YW}Access ${APP} on your trusted network:${CL}"
  echo -e "${GATEWAY}${BGN}http://${IP}/${CL}"
}

function update_script() {
  header_info
  check_container_storage
  check_container_resources
  [[ "$var_lxc_rss_bridge_php" =~ ^[0-9]+\.[0-9]+$ ]] || return 65
  # shellcheck disable=SC1091
  source /dev/stdin <<< "$var_lxc_rss_bridge_recipe" || return "$?"
  rss_bridge_admit_update || return "$?"
  rss_bridge_deploy update
}

# shellcheck disable=SC1090
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "rss-bridge" -- "$@"
