#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2021-2026 community-scripts ORG
# Author: MickLesk (CanbiZ)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://linkwarden.app/ | Github: https://github.com/linkwarden/linkwarden

# shellcheck disable=SC2034
# Read by the framework - shellcheck cannot see the caller
APP="Linkwarden"
var_tags="${var_tags:-documents-notes}"
var_cpu="${var_cpu:-2}"
var_ram="${var_ram:-4096}"
var_disk="${var_disk:-12}"
var_os="${var_os:-ubuntu}"
var_version="${var_version:-24.04}"
var_arm64="${var_arm64:-yes}"

function install_script() {
  msg_info "Installing Dependencies"
  $STD apt install -y \
    make \
    build-essential
  msg_ok "Installed Dependencies"

  NODE_VERSION="22" setup_nodejs
  PG_VERSION="16" setup_postgresql
  RUST_CRATES="monolith" setup_rust
  PG_DB_NAME="linkwardendb" PG_DB_USER="linkwarden" setup_postgresql_db

  read -r -p "${TAB3}Would you like to add Adminer? <y/N> " prompt
  if [[ "${prompt,,}" =~ ^(y|yes)$ ]]; then
    setup_adminer
  fi

  fetch_and_deploy_gh_release "linkwarden" "linkwarden/linkwarden" "tarball"

  msg_info "Installing Linkwarden (Patience)"
  SECRET_KEY="$(head /dev/urandom | tr -dc A-Za-z0-9 | head -c 32)"
  echo "Linkwarden Secret: $SECRET_KEY" >> "${HOME}/linkwarden.creds"
  cd /opt/linkwarden || exit
  yarn_ver="4.12.0"
  if [[ -f package.json ]]; then
    pkg_manager=$(jq -r '.packageManager // empty' package.json 2> /dev/null || true)
    if [[ -n "$pkg_manager" && "$pkg_manager" == yarn@* ]]; then
      yarn_spec="${pkg_manager#yarn@}"
      yarn_ver="${yarn_spec%%+*}"
    fi
  fi
  if command -v corepack > /dev/null 2>&1; then
    $STD corepack enable
    $STD corepack prepare "yarn@${yarn_ver}" --activate || true
  fi
  $STD yarn
  $STD npx playwright install-deps
  $STD npx playwright install
  cat << EOF > /opt/linkwarden/.env
NEXTAUTH_SECRET=${SECRET_KEY}
NEXTAUTH_URL=http://${LOCAL_IP}:3000
DATABASE_URL=postgresql://${PG_DB_USER}:${PG_DB_PASS}@localhost:5432/${PG_DB_NAME}
EOF
  $STD yarn prisma:generate
  $STD yarn web:build
  $STD yarn prisma:deploy
  rm -rf ~/.cargo/registry ~/.cargo/git ~/.cargo/.package-cache
  rm -rf /root/.cache/yarn
  rm -rf /opt/linkwarden/.next/cache
  msg_ok "Installed Linkwarden"

  msg_info "Creating Service"
  cat << EOF > /etc/systemd/system/linkwarden.service
[Unit]
Description=Linkwarden Service
After=network.target

[Service]
Type=exec
Environment=PATH=$PATH
WorkingDirectory=/opt/linkwarden
ExecStart=/usr/bin/yarn concurrently:start

[Install]
WantedBy=multi-user.target
EOF
  systemctl enable -q --now linkwarden
  msg_ok "Created Service"
}

function post_install_script() {
  msg_ok "Completed Successfully!\n"
  echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
  echo -e "${INFO}${YW}Access it using the following URL:${CL}"
  echo -e "${GATEWAY}${BGN}http://${IP}:3000${CL}"
}

function update_script() {
  header_info
  check_container_storage
  check_container_resources
  if [[ ! -d /opt/linkwarden ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi
  if check_for_gh_release "linkwarden" "linkwarden/linkwarden"; then
    # As on install, yarn comes from corepack below; npm refuses to replace it.
    NODE_VERSION="22" setup_nodejs
    msg_info "Stopping Service"
    systemctl stop linkwarden
    msg_ok "Stopped Service"

    RUST_CRATES="monolith" setup_rust

    msg_info "Backing up data"
    mv /opt/linkwarden/.env /opt/.env
    [ -d /opt/linkwarden/data ] && mv /opt/linkwarden/data /opt/data.bak
    rm -rf /opt/linkwarden
    msg_ok "Backed up data"

    fetch_and_deploy_gh_release "linkwarden" "linkwarden/linkwarden" "tarball" "$CHECK_UPDATE_RELEASE"

    msg_info "Updating Linkwarden"
    cd /opt/linkwarden || exit
    yarn_ver="4.12.0"
    if [[ -f package.json ]]; then
      pkg_manager=$(jq -r '.packageManager // empty' package.json 2> /dev/null || true)
      if [[ -n "$pkg_manager" && "$pkg_manager" == yarn@* ]]; then
        yarn_spec="${pkg_manager#yarn@}"
        yarn_ver="${yarn_spec%%+*}"
      fi
    fi
    if command -v corepack > /dev/null 2>&1; then
      $STD corepack enable
      $STD corepack prepare "yarn@${yarn_ver}" --activate || true
    fi
    $STD yarn
    $STD npx playwright install-deps
    $STD npx playwright install
    mv /opt/.env /opt/linkwarden/.env
    $STD yarn prisma:generate
    $STD yarn web:build
    $STD yarn prisma:deploy
    [ -d /opt/data.bak ] && mv /opt/data.bak /opt/linkwarden/data
    rm -rf ~/.cargo/registry ~/.cargo/git ~/.cargo/.package-cache
    rm -rf /root/.cache/yarn
    rm -rf /opt/linkwarden/.next/cache
    msg_ok "Updated Linkwarden"

    msg_info "Starting Service"
    systemctl start linkwarden
    msg_ok "Started Service"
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
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "linkwarden" -- "$@"
