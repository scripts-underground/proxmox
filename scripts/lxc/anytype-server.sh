#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Sourced by lxc.bootstrap — never executed directly
# Copyright (c) 2021-2026 community-scripts ORG
# Author: MickLesk (CanbiZ)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://anytype.io

# shellcheck disable=SC2034
# Read by the framework - shellcheck cannot see the caller
APP="Anytype-Server"
var_tags="${var_tags:-notes;productivity;sync}"
var_cpu="${var_cpu:-2}"
var_ram="${var_ram:-4096}"
var_disk="${var_disk:-16}"
var_os="${var_os:-ubuntu}"
var_version="${var_version:-24.04}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"

function install_script() {
  setup_mongodb
  msg_info "Configuring MongoDB Replica Set"
  # Extend the packaged configuration without losing its data/log paths.
  cat << EOF >> /etc/mongod.conf
replication:
  replSetName: "rs0"
EOF
  systemctl restart mongod
  # shellcheck disable=SC2034
  # shellcheck disable=SC2034
  for i in $(seq 1 30); do
    if mongosh --quiet --eval "db.adminCommand('ping')" &> /dev/null; then
      break
    fi
    sleep 2
  done
  $STD mongosh --eval 'rs.initiate({_id: "rs0", members: [{_id: 0, host: "127.0.0.1:27017"}]})'
  msg_ok "Configured MongoDB Replica Set"

  msg_info "Installing Redis Stack"
  setup_deb822_repo \
    "redis-stack" \
    "https://packages.redis.io/keys/deb" \
    "https://packages.redis.io/deb" \
    "jammy" \
    "main"
  $STD apt install -y redis-stack-server
  systemctl enable -q --now redis-stack-server
  msg_ok "Installed Redis Stack"

  fetch_and_deploy_gh_release "anytype" "grishy/any-sync-bundle" "prebuild" "latest" "/opt/anytype" "any-sync-bundle_*_linux_$(get_system_arch).tar.gz"
  chmod +x /opt/anytype/any-sync-bundle

  msg_info "Configuring Anytype"
  mkdir -p /opt/anytype/data/storage
  cat << EOF > /opt/anytype/.env
ANY_SYNC_BUNDLE_CONFIG=/opt/anytype/data/bundle-config.yml
ANY_SYNC_BUNDLE_CLIENT_CONFIG=/opt/anytype/data/client-config.yml
ANY_SYNC_BUNDLE_INIT_STORAGE=/opt/anytype/data/storage/
ANY_SYNC_BUNDLE_INIT_EXTERNAL_ADDRS=${LOCAL_IP}
ANY_SYNC_BUNDLE_INIT_MONGO_URI=mongodb://127.0.0.1:27017/
ANY_SYNC_BUNDLE_INIT_REDIS_URI=redis://127.0.0.1:6379/
ANY_SYNC_BUNDLE_LOG_LEVEL=info
EOF
  msg_ok "Configured Anytype"

  msg_info "Creating Service"
  cat << EOF > /etc/systemd/system/anytype.service
[Unit]
Description=Anytype Sync Server (any-sync-bundle)
After=network-online.target mongod.service redis-stack-server.service
Wants=network-online.target
Requires=mongod.service redis-stack-server.service

[Service]
Type=simple
User=root
WorkingDirectory=/opt/anytype
EnvironmentFile=/opt/anytype/.env
ExecStart=/opt/anytype/any-sync-bundle start-bundle
Restart=on-failure
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF
  systemctl enable -q --now anytype
  msg_ok "Created Service"
}

function post_install_script() {
  msg_ok "Completed Successfully!\n"
  echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
  echo -e "${INFO}${YW} Import this client config into Anytype: /opt/anytype/data/client-config.yml${CL}"
  echo -e "${TAB}${GATEWAY}${BGN}Sync server: ${IP} (33010/TCP, 33020/UDP; no web UI)${CL}"
}

function update_script() {
  header_info
  check_container_storage
  check_container_resources
  if [[ ! -f /opt/anytype/any-sync-bundle ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi
  # Redis revoked its earlier signing key in December 2026; this replaces a stored copy.
  setup_deb822_repo \
    "redis-stack" \
    "https://packages.redis.io/keys/deb" \
    "https://packages.redis.io/deb" \
    "jammy" \
    "main" || return $?

  if check_for_gh_release "anytype" "grishy/any-sync-bundle"; then
    msg_info "Stopping Service"
    systemctl stop anytype
    msg_ok "Stopped Service"
    # Bundle configuration/storage may be redirected by the saved environment.
    # Replace release files only; never remove old-only operator state.
    local -a CLEAN_INSTALL_KEEP_PATHS=("${CLEAN_INSTALL_KEEP_PATHS[@]}" .env data)
    CLEAN_INSTALL=0 fetch_and_deploy_gh_release "anytype" "grishy/any-sync-bundle" "prebuild" "$CHECK_UPDATE_RELEASE" "/opt/anytype" "any-sync-bundle_*_linux_$(get_system_arch).tar.gz"
    chmod +x /opt/anytype/any-sync-bundle
    msg_info "Starting Service"
    systemctl start anytype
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
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "anytype-server" -- "$@"
