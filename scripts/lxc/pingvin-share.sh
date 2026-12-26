#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2026 scripts-underground.org
# Author: Alex Indigo (alexindigo)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://github.com/stonith404/pingvin-share

# shellcheck disable=SC2034
APP="Pingvin Share"
var_tags="${var_tags:-file-sharing}"
var_cpu="${var_cpu:-2}"
var_ram="${var_ram:-2048}"
var_disk="${var_disk:-8}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"
var_lxc_git_repo="${var_lxc_git_repo:-stonith404/pingvin-share}"

pingvin_dependencies() {
  msg_info "Installing Dependencies"
  $STD apt install -y git curl openssl build-essential python3 caddy || return $?
  msg_ok "Installed Dependencies"
  NODE_VERSION="24" setup_nodejs
}

# One absolute database path serves the migration, seed and application steps.
# Only a missing file or the never-working file from earlier installs is written.
pingvin_write_env() (
  local env=/opt/pingvin-share/.env
  mkdir -p /opt/pingvin-share/data || return $?
  if [[ -e "$env" || -L "$env" ]]; then
    [[ "$(< "$env")" == $'DATABASE_URL=file:./data/pingvin-share.db\nPORT=80' ]] || return 0
  fi
  umask 077
  cat << EOF > "$env.new" || return $?
DATABASE_URL=file:/opt/pingvin-share/data/pingvin-share.db?connection_limit=1
DATA_DIRECTORY=/opt/pingvin-share/data
CONFIG_FILE=/opt/pingvin-share/config.yaml
BACKEND_PORT=8080
PORT=3333
API_URL=http://127.0.0.1:8080
NODE_ENV=production
NEXT_TELEMETRY_DISABLED=1
EOF
  mv -f "$env.new" "$env"
)

# The backend and frontend are separate packages; the repository root has no build.
pingvin_build() (
  export NEXT_TELEMETRY_DISABLED=1
  cd /opt/pingvin-share/backend || return $?
  $STD npm ci --include=dev || return $?
  $STD npx prisma generate || return $?
  $STD npm run build || return $?
  cd /opt/pingvin-share/frontend || return $?
  $STD npm ci --include=dev || return $?
  $STD npm run build || return $?
  if [[ ! -f /opt/pingvin-share/backend/dist/src/main.js || ! -f .next/BUILD_ID ]]; then
    msg_error "The Pingvin Share build is incomplete"
    return 252
  fi
)

pingvin_unit() {
  local role=$1 script=start
  [[ "$role" != backend ]] || script=prod
  cat << EOF
[Unit]
Description=Pingvin Share ($role)
After=network.target

[Service]
Type=simple
User=root
WorkingDirectory=/opt/pingvin-share/$role
EnvironmentFile=/opt/pingvin-share/.env
ExecStart=/usr/bin/npm run $script
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
}

# The exact unit from older versions of this script. It started a file the build
# never made.
pingvin_has_old_unit() {
  cmp -s - /etc/systemd/system/pingvin-share.service << EOF
[Unit]
Description=Pingvin Share
After=network.target

[Service]
Type=simple
User=root
WorkingDirectory=/opt/pingvin-share
EnvironmentFile=/opt/pingvin-share/.env
ExecStart=/usr/bin/node /opt/pingvin-share/backend/dist/main.js
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
}

# An operator's own unit from before the split would start a second backend. It is
# never replaced; it only has to name the frontend.
pingvin_has_backend_unit() {
  local unit=/etc/systemd/system/pingvin-share.service text
  ! pingvin_has_old_unit || return 1
  text=$(grep -hE '^(WorkingDirectory|ExecStart)=' "$unit" "$unit.d"/*.conf 2> /dev/null) || true
  [[ "$text" != *frontend* ]] || return 1
  grep -qE '^(WorkingDirectory=/opt/pingvin-share(/backend)?/?$|ExecStart=.*/opt/pingvin-share/backend/)' <<< "$text"
}

pingvin_write_services() {
  local unit=/etc/systemd/system/pingvin-share
  pingvin_unit backend > "$unit-backend.service" || return $?
  if [[ ! -e "$unit.service" ]] || pingvin_has_old_unit; then
    pingvin_unit frontend > "$unit.service" || return $?
  fi
  # Same routing as upstream's image, on the advertised port.
  cat << EOF > /etc/caddy/Caddyfile || return $?
:80 {
	reverse_proxy /api/* http://127.0.0.1:8080
	reverse_proxy http://127.0.0.1:3333
}
EOF
  systemctl daemon-reload
}

# Only the hooks and var_lxc_* context enter the cold bundles.
var_lxc_pingvin_share_recipe=$(declare -f pingvin_dependencies pingvin_write_env pingvin_build pingvin_unit pingvin_has_old_unit pingvin_has_backend_unit pingvin_write_services)

function install_script() {
  # shellcheck disable=SC1091
  source /dev/stdin <<< "$var_lxc_pingvin_share_recipe" || return $?
  pingvin_dependencies || return $?

  fetch_and_deploy_gh_release "pingvin-share" "$var_lxc_git_repo" "tarball"

  msg_info "Installing Pingvin Share"
  pingvin_write_env || return $?
  pingvin_build || return $?
  msg_ok "Installed Pingvin Share"

  msg_info "Creating Services"
  pingvin_write_services || return $?
  systemctl enable -q --now pingvin-share-backend pingvin-share caddy
  systemctl restart caddy
  msg_ok "Created Services"
}

function post_install_script() {
  msg_ok "Completed successfully!\n"
  echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
  echo -e "${INFO}${YW}Access it using the following URL:${CL}"
  echo -e "${GATEWAY}${BGN}http://${IP}${CL}"
}

function update_script() {
  header_info
  check_container_storage
  check_container_resources

  if [[ ! -d /opt/pingvin-share ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi

  if check_for_gh_release "pingvin-share" "$var_lxc_git_repo"; then
    # shellcheck disable=SC1091
    source /dev/stdin <<< "$var_lxc_pingvin_share_recipe" || return $?
    if pingvin_has_backend_unit; then
      msg_error "pingvin-share.service has your own changes, but it must now run only the web interface. Nothing was updated. Merge your changes into this unit, save it as /etc/systemd/system/pingvin-share.service, run systemctl daemon-reload, then update again:"
      pingvin_unit frontend
      return 65
    fi
    pingvin_dependencies || return $?

    msg_info "Updating ${APP}"
    systemctl stop pingvin-share
    [[ ! -f /etc/systemd/system/pingvin-share-backend.service ]] || systemctl stop pingvin-share-backend
    # Uploads, databases, settings and custom logos are never replaced.
    local -a CLEAN_INSTALL_KEEP_PATHS=("${CLEAN_INSTALL_KEEP_PATHS[@]}" .env config.yaml data backend/data backend/prisma/data frontend/public/img)
    CLEAN_INSTALL=1 CLEAN_INSTALL_KEEP_UNKNOWN=1 fetch_and_deploy_gh_release "pingvin-share" "$var_lxc_git_repo" "tarball" "$CHECK_UPDATE_RELEASE" || return $?
    pingvin_write_env || return $?
    pingvin_build || return $?
    # Earlier installs had one service that could not serve the web interface.
    if [[ ! -f /etc/systemd/system/pingvin-share-backend.service ]]; then
      pingvin_write_services || return $?
      systemctl enable -q pingvin-share-backend caddy
      systemctl restart caddy
    fi
    systemctl start pingvin-share-backend pingvin-share
    msg_ok "Updated successfully!"
  else
    local release_status=$?
    [[ "$release_status" == 1 ]] || return "$release_status"
  fi
  exit
}

# framework bootstrap
# shellcheck disable=SC1090
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "pingvin-share" -- "$@"
