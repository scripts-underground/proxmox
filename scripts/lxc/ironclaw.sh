#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Sourced by lxc.bootstrap — never executed directly
# Copyright (c) 2021-2026 community-scripts ORG
# Author: MickLesk (CanbiZ)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://github.com/nearai/ironclaw

# shellcheck disable=SC2034
# Read by the framework - shellcheck cannot see the caller
APP="IronClaw"
var_tags="${var_tags:-ai;agent;security}"
var_cpu="${var_cpu:-2}"
var_ram="${var_ram:-2048}"
var_disk="${var_disk:-8}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"

function install_script() {
  fetch_and_deploy_gh_release "ironclaw-bin" "nearai/ironclaw" "prebuild" "latest" "/usr/local/bin" \
    "ironclaw-$(get_system_arch both x86_64 aarch64)-unknown-linux-gnu.tar.gz"
  chmod +x /usr/local/bin/ironclaw

  msg_info "Configuring IronClaw"
  mkdir -p /root/.ironclaw/reborn/workspace
  # Its output contains the login token.
  /usr/local/bin/ironclaw onboard --no-service < /dev/null > /dev/null
  msg_ok "Configured IronClaw"

  msg_info "Creating Service"
  cat << EOF > /etc/systemd/system/ironclaw.service
[Unit]
Description=IronClaw AI Agent
After=network.target

[Service]
Type=simple
User=root
WorkingDirectory=/root/.ironclaw/reborn/workspace
ExecStart=/usr/local/bin/ironclaw serve --host 0.0.0.0 --port 3000
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
  systemctl enable -q --now ironclaw
  msg_ok "Created Service"
}

function post_install_script() {
  msg_ok "Completed Successfully!\n"
  echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
  echo -e "${INFO}${YW} Next Steps:${CL}"
  echo -e "${TAB}1. Choose an AI provider, in the container:${CL}"
  echo -e "${TAB}${TAB}${BGN}ironclaw onboard --no-service && systemctl restart ironclaw${CL}"
  echo -e "${TAB}2. Access the Web UI at:${CL}"
  echo -e "${GATEWAY}${BGN}http://${IP}:3000${CL}"
  echo -e "${TAB}${INFO}${YW} Log in with the token from:${CL}"
  echo -e "${TAB}${BGN}cat /root/.ironclaw/reborn/webui-token${CL}"
}

function update_script() {
  header_info
  check_container_storage
  check_container_resources

  if [[ ! -f /usr/local/bin/ironclaw ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi

  # IronClaw 1.x is a new program that does not read the data of 0.x.
  if [[ ! -d /root/.ironclaw/reborn ]]; then
    msg_warn "IronClaw 1.x cannot take over the data of this 0.x installation, so it is not updated."
    msg_warn "Install IronClaw in a new container to move to 1.x."
    # An earlier version of this update stopped it before a download that failed.
    systemctl start ironclaw
    exit
  fi

  if check_for_gh_release "ironclaw-bin" "nearai/ironclaw"; then
    msg_info "Stopping Service"
    systemctl stop ironclaw
    msg_ok "Stopped Service"

    fetch_and_deploy_gh_release "ironclaw-bin" "nearai/ironclaw" "prebuild" "$CHECK_UPDATE_RELEASE" "/usr/local/bin" \
      "ironclaw-$(get_system_arch both x86_64 aarch64)-unknown-linux-gnu.tar.gz"
    chmod +x /usr/local/bin/ironclaw

    msg_info "Starting Service"
    systemctl start ironclaw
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
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "ironclaw" -- "$@"
