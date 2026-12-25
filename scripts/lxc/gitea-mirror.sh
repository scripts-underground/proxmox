#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Sourced by lxc.bootstrap — never executed directly
# Copyright (c) 2021-2026 community-scripts ORG
# Author: CrazyWolf13
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://github.com/RayLabsHQ/gitea-mirror

# shellcheck disable=SC2034
# Read by the framework - shellcheck cannot see the caller
APP="gitea-mirror"
var_tags="${var_tags:-mirror;gitea}"
var_cpu="${var_cpu:-2}"
var_ram="${var_ram:-2048}"
var_disk="${var_disk:-6}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"

function install_script() {
  msg_info "Installing Dependencies"
  $STD apt install -y build-essential sqlite3 unzip git curl openssl
  msg_ok "Installed Dependencies"
  msg_info "Installing Dependencies"
  msg_ok "Installed Dependencies"

  msg_info "Installing Bun"
  export BUN_INSTALL=/opt/bun
  $STD run_downloaded_script https://bun.sh/install bash
  ln -sf /opt/bun/bin/bun /usr/local/bin/bun
  ln -sf /opt/bun/bin/bun /usr/local/bin/bunx
  msg_ok "Installed Bun"

  fetch_and_deploy_gh_release "gitea-mirror" "RayLabsHQ/gitea-mirror" "tarball"

  msg_info "Setting up ${APP}"
  cd /opt/gitea-mirror || exit
  $STD bun run setup
  $STD bun run build
  APP_VERSION=$(grep -o '"version": *"[^"]*"' package.json | cut -d'"' -f4)
  APP_SECRET=$(openssl rand -base64 32)
  cat << EOF > /opt/gitea-mirror.env
# See here for config options: https://github.com/RayLabsHQ/gitea-mirror/blob/main/docs/ENVIRONMENT_VARIABLES.md
NODE_ENV=production
HOST=0.0.0.0
PORT=4321
DATABASE_URL=sqlite://data/gitea-mirror.db
BETTER_AUTH_URL=http://${LOCAL_IP}:4321
BETTER_AUTH_SECRET=${APP_SECRET}
npm_package_version=${APP_VERSION}
EOF
  msg_ok "Set up ${APP}"

  msg_info "Creating Service"
  cat << EOF > /etc/systemd/system/gitea-mirror.service
[Unit]
Description=Gitea Mirror
After=network.target

[Service]
Type=simple
WorkingDirectory=/opt/gitea-mirror
ExecStart=/usr/local/bin/bun dist/server/entry.mjs
Restart=on-failure
RestartSec=10
EnvironmentFile=/opt/gitea-mirror.env

[Install]
WantedBy=multi-user.target
EOF
  systemctl enable -q --now gitea-mirror
  msg_ok "Created Service"
}

function post_install_script() {
  msg_ok "Completed Successfully!\n"
  echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
  echo -e "${INFO}${YW} Access it using the following URL:${CL}"
  echo -e "${TAB}${GATEWAY}${BGN}http://${IP}:4321${CL}"
}

function update_script() {
  header_info
  check_container_storage
  check_container_resources
  if [[ ! -d /opt/gitea-mirror ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi

  APP_VERSION=$(grep -o '"version": *"[^"]*"' /opt/gitea-mirror/package.json | cut -d'"' -f4)
  if [[ $APP_VERSION =~ ^2\. ]]; then
    if [[ "${PHS_SILENT:-0}" == "1" ]]; then
      msg_warn "Version $APP_VERSION detected. Major version upgrade requires interactive confirmation, skipping."
      exit 75
    fi
    msg_warn "WARNING: Version $APP_VERSION detected!"
    msg_warn "Updating from version 2.x will CLEAR ALL CONFIGURATION."
    msg_warn "This includes: API tokens, User settings, Repository configurations, All custom settings"
    echo ""
    read -r -p "Do you want to continue? (y/N): " CONFIRM
    if [[ ! "$CONFIRM" =~ ^[Yy]$ ]]; then
      exit 0
    fi
    msg_warn "FINAL WARNING: This update WILL clear all configuration!"
    msg_warn "Please ensure you have backed up API tokens, custom configurations, and repository settings."
    echo ""
    read -r -p "Final confirmation - proceed? (y/N): " CONFIRM2
    if [[ ! "$CONFIRM2" =~ ^[Yy]$ ]]; then
      msg_info "Update cancelled. Please backup your configuration before proceeding."
      exit 0
    fi
    msg_info "Proceeding with version $APP_VERSION update. All configuration will be cleared as warned."
    rm -rf /opt/gitea-mirror
  fi

  if [[ ! -f /opt/gitea-mirror.env ]]; then
    msg_info "Detected old Enviroment, updating files"
    APP_SECRET=$(openssl rand -base64 32)
    cat << EOF > /opt/gitea-mirror.env
# See here for config options: https://github.com/RayLabsHQ/gitea-mirror/blob/main/docs/ENVIRONMENT_VARIABLES.md
NODE_ENV=production
HOST=0.0.0.0
PORT=4321
DATABASE_URL=sqlite://data/gitea-mirror.db
BETTER_AUTH_URL=http://${LOCAL_IP}:4321
BETTER_AUTH_SECRET=${APP_SECRET}
npm_package_version=${APP_VERSION}
EOF
    rm /etc/systemd/system/gitea-mirror.service
    cat << EOF > /etc/systemd/system/gitea-mirror.service
[Unit]
Description=Gitea Mirror
After=network.target

[Service]
Type=simple
WorkingDirectory=/opt/gitea-mirror
ExecStart=/usr/local/bin/bun dist/server/entry.mjs
Restart=on-failure
RestartSec=10
EnvironmentFile=/opt/gitea-mirror.env

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    msg_ok "Old Enviroment fixed"
  fi

  ensure_dependencies git

  if check_for_gh_release "gitea-mirror" "RayLabsHQ/gitea-mirror"; then
    msg_info "Stopping Services"
    systemctl stop gitea-mirror
    msg_ok "Services Stopped"

    msg_info "Backup Data"
    mkdir -p /opt/gitea-mirror-backup/data
    cp -r /opt/gitea-mirror/data/* /opt/gitea-mirror-backup/data/
    msg_ok "Backup Data"

    msg_info "Installing Bun"
    export BUN_INSTALL=/opt/bun
    $STD run_downloaded_script https://bun.sh/install bash
    ln -sf /opt/bun/bin/bun /usr/local/bin/bun
    ln -sf /opt/bun/bin/bun /usr/local/bin/bunx
    msg_ok "Installed Bun"

    CLEAN_INSTALL=1 fetch_and_deploy_gh_release "gitea-mirror" "RayLabsHQ/gitea-mirror" "tarball" "$CHECK_UPDATE_RELEASE"

    msg_info "Updating and rebuilding ${APP}"
    cd /opt/gitea-mirror || exit
    $STD bun run setup
    $STD bun run build
    APP_VERSION=$(grep -o '"version": *"[^"]*"' package.json | cut -d'"' -f4)
    sed -i.bak "s|^npm_package_version=.*|npm_package_version=${APP_VERSION}|" /opt/gitea-mirror.env
    msg_ok "Updated and rebuilt ${APP}"

    msg_info "Restoring Data"
    cp -r /opt/gitea-mirror-backup/data/* /opt/gitea-mirror/data
    msg_ok "Restored Data"

    msg_info "Starting Service"
    systemctl start gitea-mirror
    msg_ok "Service Started"
    msg_ok "Updated successfully!"
  else
    local release_status=$?
    [[ "$release_status" == 1 ]] || return "$release_status"
  fi
  exit
}

# framework bootstrap
# shellcheck disable=SC1090
# Dynamic URL resolved at runtime - shellcheck cannot follow
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "gitea-mirror" -- "$@"
