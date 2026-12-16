#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2021-2026 community-scripts ORG
# Author: Nicolas Pastorello (opastorello)
# Author: Alex Indigo (alexindigo)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://victoriametrics.com/products/victorialogs/

APP="VictoriaLogs"
var_tags="${var_tags:-logging;monitoring}"
var_cpu="${var_cpu:-2}"
var_ram="${var_ram:-2048}"
var_disk="${var_disk:-10}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_unprivileged="${var_unprivileged:-1}"
var_arm64="${var_arm64:-yes}"
var_lxc_release="${var_lxc_release:-latest}"

function install_script() {
  local release="$var_lxc_release" arch
  if [[ "$release" == latest ]]; then
    release=$(get_latest_github_release VictoriaMetrics/VictoriaLogs false) || return $?
  fi
  arch=$(get_system_arch)

  msg_info "Preparing VictoriaLogs Directories"
  if ! id -u victorialogs > /dev/null 2>&1; then
    useradd --system --user-group --home-dir /var/lib/victorialogs --shell /usr/sbin/nologin victorialogs
  fi
  install -d -m 0750 -o victorialogs -g victorialogs /var/lib/victorialogs /var/lib/victorialogs/tmp
  install -d -m 0750 /etc/victorialogs
  install -d -m 0755 /opt/victorialogs
  msg_ok "Prepared VictoriaLogs Directories"

  CLEAN_INSTALL=1 fetch_and_deploy_gh_release vlutils VictoriaMetrics/VictoriaLogs prebuild "$release" \
    /opt/vlutils "vlutils-linux-${arch}-v*[0-9].tar.gz"
  _gh_deploy_archive_binary victorialogs VictoriaMetrics/VictoriaLogs "$release" \
    /opt/victorialogs/victoria-logs-prod "victoria-logs-linux-${arch}-v*[0-9].tar.gz" victoria-logs-prod

  msg_info "Creating VictoriaLogs Service"
  install -m 0640 /dev/null /etc/victorialogs/victorialogs.env
  cat > /etc/victorialogs/victorialogs.env << 'EOF'
VL_storageDataPath=/var/lib/victorialogs
VL_httpListenAddr=:80
VL_syslog_listenAddr_tcp=:514
VL_syslog_listenAddr_udp=:514
VL_retentionPeriod=7d
TMPDIR=/var/lib/victorialogs/tmp
EOF
  cat > /etc/systemd/system/victorialogs.service << 'EOF'
[Unit]
Description=VictoriaLogs Service
After=network.target

[Service]
Type=simple
User=victorialogs
Group=victorialogs
WorkingDirectory=/var/lib/victorialogs
EnvironmentFile=/etc/victorialogs/victorialogs.env
ExecStart=/opt/victorialogs/victoria-logs-prod -envflag.enable -envflag.prefix=VL_
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
Restart=on-failure
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF
  systemctl enable -q --now victorialogs
  msg_ok "Created VictoriaLogs Service"
}

function post_install_script() {
  echo -e "${INFO}${YW}VictoriaLogs web UI:${CL}"
  echo -e "${TAB}${GATEWAY}${BGN}http://${IP}/select/vmui/${CL}"
  echo -e "${INFO}${YW}Syslog ingestion (TCP/UDP):${CL} ${IP}:514"
  echo -e "${INFO}${YW}Settings:${CL} /etc/victorialogs/victorialogs.env"
}

function update_script() {
  header_info
  check_container_storage
  check_container_resources

  if [[ ! -x /opt/victorialogs/victoria-logs-prod || ! -f /etc/victorialogs/victorialogs.env ||
    ! -f /etc/systemd/system/victorialogs.service ]]; then
    msg_error "No complete ${APP} installation found"
    return 1
  fi

  local pin="$var_lxc_release" arch
  [[ "$pin" != latest ]] || pin=''
  if check_for_gh_release victorialogs VictoriaMetrics/VictoriaLogs "$pin"; then
    arch=$(get_system_arch)
    CLEAN_INSTALL=1 fetch_and_deploy_gh_release vlutils VictoriaMetrics/VictoriaLogs prebuild "$CHECK_UPDATE_RELEASE" \
      /opt/vlutils "vlutils-linux-${arch}-v*[0-9].tar.gz"
    _gh_deploy_archive_binary victorialogs VictoriaMetrics/VictoriaLogs "$CHECK_UPDATE_RELEASE" \
      /opt/victorialogs/victoria-logs-prod "victoria-logs-linux-${arch}-v*[0-9].tar.gz" victoria-logs-prod
    msg_info "Restarting VictoriaLogs Service"
    systemctl restart victorialogs
    msg_ok "Updated VictoriaLogs"
  else
    local status=$?
    [[ "$status" == 1 ]] || return "$status"
  fi
}

# shellcheck disable=SC1090
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "victorialogs" -- "$@"
