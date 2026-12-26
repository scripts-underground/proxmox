#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Sourced by lxc.bootstrap — never executed directly
# Copyright (c) 2021-2026 community-scripts ORG
# Author: tteck (tteckster)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://ombi.io/ | Github: https://github.com/Ombi-app/Ombi

# shellcheck disable=SC2034
# Read by the framework - shellcheck cannot see the caller
APP="Ombi"
var_tags="${var_tags:-media}"
var_cpu="${var_cpu:-1}"
var_ram="${var_ram:-1024}"
var_disk="${var_disk:-4}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"

function install_script() {
  msg_info "Installing Dependencies"
  $STD apt install -y libicu-dev
  msg_ok "Installed Dependencies"

  fetch_and_deploy_gh_release "ombi" "Ombi-app/Ombi" "prebuild" "latest" "/opt/ombi" "linux-$(get_system_arch both x64 arm64).tar.gz"

  msg_info "Creating Service"
  cat << EOF > /etc/systemd/system/ombi.service
[Unit]
Description=Ombi
After=syslog.target network-online.target

[Service]
ExecStart=/opt/ombi/./Ombi
WorkingDirectory=/opt/ombi
Restart=always

[Install]
WantedBy=multi-user.target
EOF
  systemctl enable -q --now ombi
  msg_ok "Created Service"
}

function post_install_script() {
  msg_ok "Completed successfully!\n"
  echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
  echo -e "${INFO}${YW}Access it using the following URL:${CL}"
  echo -e "${GATEWAY}${BGN}http://${IP}:5000${CL}"
}

function update_script() {
  header_info
  check_container_storage
  check_container_resources
  if [[ ! -d /opt/ombi ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi
  if check_for_gh_release "ombi" "Ombi-app/Ombi"; then
    msg_info "Stopping Service"
    systemctl stop ombi
    msg_ok "Stopped Service"

    # An earlier version of this update moved these to /opt, and left them there when
    # its download failed.
    local file
    for file in Ombi.db OmbiExternal.db OmbiSettings.db database.json; do
      [[ -f "/opt/$file" ]] || continue
      if [[ -e "/opt/ombi/$file" ]]; then
        msg_warn "Ombi uses /opt/ombi/$file; an earlier update left another copy in /opt/$file"
      else
        mv "/opt/$file" "/opt/ombi/$file"
      fi
    done

    # Copy the release over the install instead of wiping it, so the databases,
    # database.json and logs next to the app stay in place.
    CLEAN_INSTALL=0 fetch_and_deploy_gh_release "ombi" "Ombi-app/Ombi" "prebuild" "$CHECK_UPDATE_RELEASE" "/opt/ombi" "linux-$(get_system_arch both x64 arm64).tar.gz"

    msg_info "Starting Service"
    systemctl start ombi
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
# Dynamic URL resolved at runtime
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "ombi" -- "$@"
