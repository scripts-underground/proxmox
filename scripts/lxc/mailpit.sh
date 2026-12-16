#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2021-2026 community-scripts ORG
# Author: MickLesk (CanbiZ)
# Author: Alex Indigo (alexindigo)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://mailpit.axllent.org/

# shellcheck disable=SC2034
APP="Mailpit"
var_tags="${var_tags:-email;development;developer-tools}"
var_cpu="${var_cpu:-1}"
var_ram="${var_ram:-512}"
var_disk="${var_disk:-2}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"

function install_script() {
  local arch
  arch=$(get_system_arch)

  msg_info "Preparing Mailpit Account and State"
  if ! id -u mailpit > /dev/null 2>&1; then
    useradd --system --user-group --home-dir /var/lib/mailpit --shell /usr/sbin/nologin mailpit
  fi
  install -d -m 0750 -o mailpit -g mailpit /var/lib/mailpit /var/lib/mailpit/tmp
  install -d -m 0750 -o root -g root /etc/mailpit
  msg_ok "Prepared Mailpit Account and State"

  fetch_and_deploy_gh_release "mailpit" "axllent/mailpit" "prebuild" "latest" "/opt/mailpit" "mailpit-linux-${arch}.tar.gz"

  msg_info "Creating Mailpit Service"
  if [[ ! -e /etc/mailpit/mailpit.env ]]; then
    (
      umask 027
      cat << 'EOF' > /etc/mailpit/mailpit.env
MP_DATABASE=/var/lib/mailpit/mailpit.db
MP_UI_BIND_ADDR=0.0.0.0:80
MP_SMTP_BIND_ADDR=0.0.0.0:25
MP_DISABLE_VERSION_CHECK=true
EOF
    )
  fi
  cat << 'EOF' > /etc/systemd/system/mailpit.service
[Unit]
Description=Mailpit SMTP capture server
After=network.target

[Service]
User=mailpit
Group=mailpit
WorkingDirectory=/var/lib/mailpit
Environment=TMPDIR=/var/lib/mailpit/tmp
EnvironmentFile=/etc/mailpit/mailpit.env
ExecStart=/opt/mailpit/mailpit
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=true
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF
  # The stock Debian template enables loopback-only Postfix on SMTP port 25.
  if [[ $(dpkg-query -W -f='${db:Status-Status}' postfix 2> /dev/null) == installed ]]; then
    local postfix_interfaces
    postfix_interfaces=$(postconf -h inet_interfaces)
    if [[ "$postfix_interfaces" == loopback-only ]]; then
      systemctl disable --now postfix.service
    fi
  fi
  systemctl enable -q --now mailpit
  msg_ok "Created Mailpit Service"
}

function post_install_script() {
  echo -e "${INFO}${YW}Mailpit web inbox:${CL} ${GATEWAY}${BGN}http://${IP}${CL}"
  echo -e "${INFO}${YW}SMTP server:${CL} ${GATEWAY}${BGN}${IP}:25${CL}"
}

function update_script() {
  header_info
  check_container_storage
  check_container_resources

  if [[ ! -d /opt/mailpit || ! -f /etc/mailpit/mailpit.env ]]; then
    msg_error "No ${APP} Installation Found!"
    return 1
  fi

  if check_for_gh_release "mailpit" "axllent/mailpit"; then
    local arch
    arch=$(get_system_arch)
    msg_info "Stopping Mailpit"
    systemctl stop mailpit
    msg_ok "Stopped Mailpit"

    fetch_and_deploy_gh_release "mailpit" "axllent/mailpit" "prebuild" "$CHECK_UPDATE_RELEASE" "/opt/mailpit" "mailpit-linux-${arch}.tar.gz"

    msg_info "Starting Mailpit"
    systemctl start mailpit
    msg_ok "Updated Mailpit"
  else
    local status=$?
    [[ "$status" == 1 ]] || return "$status"
  fi
}

# shellcheck disable=SC1090
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "mailpit" -- "$@"
