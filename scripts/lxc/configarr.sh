#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Sourced by lxc.bootstrap — never executed directly
# Copyright (c) 2021-2026 community-scripts ORG
# Author: finkerle
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://github.com/raydak-labs/configarr

# shellcheck disable=SC2034
APP="Configarr"
var_tags="${var_tags:-arr}"
var_cpu="${var_cpu:-1}"
var_ram="${var_ram:-512}"
var_disk="${var_disk:-4}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"

function install_script() {
  msg_info "Installing Dependencies"
  $STD apt install -y git
  msg_ok "Installed Dependencies"
  fetch_and_deploy_gh_release "configarr" "raydak-labs/configarr" "prebuild" "latest" "/opt/configarr" "configarr-linux-$(get_system_arch both x64 arm64).tar.xz"
  cat << 'EOF' > /opt/configarr/.env
ROOT_PATH=/opt/configarr
CUSTOM_REPO_ROOT=/opt/configarr/custom
CONFIG_LOCATION=/opt/configarr/config.yml
SECRETS_LOCATION=/opt/configarr/secrets.yml
EOF
  msg_info "Creating Service"
  cat << 'EOF' > /etc/systemd/system/configarr-task.service
[Unit]
Description=Configarr
[Service]
Type=simple
WorkingDirectory=/opt/configarr
ExecStart=/opt/configarr/configarr
EOF
  cat << 'EOF' > /etc/systemd/system/configarr-task.timer
[Unit]
Description=Configarr Timer
[Timer]
OnBootSec=2min
OnUnitActiveSec=5min
[Install]
WantedBy=timers.target
EOF
  systemctl enable -q --now configarr-task.timer
  msg_ok "Created Service"
}

function post_install_script() {
  msg_ok "Completed Successfully!\n"
  echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
  echo -e "${INFO}${YW} Configarr has no web page. In the container, write your settings to:${CL}"
  echo -e "${TAB}${BGN}/opt/configarr/config.yml${CL}"
  echo -e "${INFO}${YW} It applies them every 5 minutes. See the last run with:${CL}"
  echo -e "${TAB}${BGN}journalctl -u configarr-task${CL}"
}

function update_script() {
  header_info
  check_container_storage
  check_container_resources
  if [[ ! -d /opt/configarr ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi
  if check_for_gh_release "configarr" "raydak-labs/configarr"; then
    msg_info "Stopping Timer"
    systemctl stop configarr-task.timer
    msg_ok "Stopped Timer"
    # An earlier version of this update emptied the folder and could stop before it put
    # these back.
    local file saved
    for file in config.yml secrets.yml .env; do
      saved=/opt/configarr.backup/files/opt/configarr/$file
      if [[ ! -e "/opt/configarr/$file" && -f "$saved" ]]; then
        cp -p "$saved" "/opt/configarr/$file"
      fi
    done

    # Copy the release over the install instead of wiping it, so the configuration and
    # the user's own templates stay in place.
    CLEAN_INSTALL=0 fetch_and_deploy_gh_release "configarr" "raydak-labs/configarr" "prebuild" "$CHECK_UPDATE_RELEASE" "/opt/configarr" "configarr-linux-$(get_system_arch both x64 arm64).tar.xz"
    msg_info "Starting Timer"
    systemctl start configarr-task.timer
    msg_ok "Started Timer"
    msg_ok "Updated successfully!"
  else
    local release_status=$?
    [[ "$release_status" == 1 ]] || return "$release_status"
  fi
  exit
}

# shellcheck disable=SC1090
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "configarr" -- "$@"
