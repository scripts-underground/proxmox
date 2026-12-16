#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2021-2026 community-scripts ORG
# Author: MickLesk (CanbiZ)
# Author: Alex Indigo (alexindigo)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://unpackerr.zip/

APP="Unpackerr"
var_tags="${var_tags:-arr;automation;download-utility}"
var_cpu="${var_cpu:-1}"
var_ram="${var_ram:-512}"
var_disk="${var_disk:-2}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"

function install_script() {
  local arch
  arch=$(get_system_arch) || return $?

  msg_info "Preparing Unpackerr"
  if ! id -u unpackerr > /dev/null 2>&1; then
    useradd --system --user-group --home-dir /var/lib/unpackerr --shell /usr/sbin/nologin unpackerr
  fi
  install -d -m 0750 -o unpackerr -g unpackerr \
    /var/lib/unpackerr /var/lib/unpackerr/tmp /var/lib/unpackerr/watch /var/lib/unpackerr/extracted
  install -d -m 0750 -o root -g unpackerr /etc/unpackerr
  install -d -m 0755 -o root -g root /opt/unpackerr
  _gh_deploy_archive_binary unpackerr Unpackerr/unpackerr latest /opt/unpackerr/unpackerr \
    "unpackerr_*_linux_${arch}.tar.gz" unpackerr
  msg_ok "Prepared Unpackerr"

  msg_info "Configuring Unpackerr"
  install -m 0640 -o root -g unpackerr /dev/null /etc/unpackerr/unpackerr.conf
  cat > /etc/unpackerr/unpackerr.conf << 'EOF'
quiet = false
parallel = 1
file_mode = "0644"
dir_mode = "0755"
interval = "2m"
start_delay = "1m"
log_file = "/var/lib/unpackerr/unpackerr.log"
log_file_mode = "0600"
keep_history = 400

[webserver]
listen_addr = ""
metrics = false

[folder.default]
path = "/var/lib/unpackerr/watch"
extract_path = "/var/lib/unpackerr/extracted"
interval = "0s"
delete_after = "0s"
delete_files = false
delete_original = false
move_back = false
EOF
  cat > /etc/systemd/system/unpackerr.service << 'EOF'
[Unit]
Description=Unpackerr Service

[Service]
Type=simple
User=unpackerr
Group=unpackerr
WorkingDirectory=/var/lib/unpackerr
Environment=TMPDIR=/var/lib/unpackerr/tmp
ExecStart=/opt/unpackerr/unpackerr --config /etc/unpackerr/unpackerr.conf
Restart=on-failure
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF
  $STD systemctl enable -q --now unpackerr.service
  msg_ok "Configured Unpackerr"
}

function post_install_script() {
  echo -e "${INFO}${YW}Watched inbox:${CL} /var/lib/unpackerr/watch"
  echo -e "${INFO}${YW}Extracted files:${CL} /var/lib/unpackerr/extracted"
  echo -e "${INFO}${YW}Settings:${CL} /etc/unpackerr/unpackerr.conf"
  echo -e "${INFO}${YW}The web UI is disabled by default.${CL}"
}

function update_script() {
  header_info
  check_container_storage
  check_container_resources

  if [[ ! -x /opt/unpackerr/unpackerr || ! -f /etc/unpackerr/unpackerr.conf ||
    ! -f /etc/systemd/system/unpackerr.service || ! -d /var/lib/unpackerr ]]; then
    msg_error "No complete ${APP} installation found"
    return 1
  fi

  local arch status
  if check_for_gh_release unpackerr Unpackerr/unpackerr; then
    arch=$(get_system_arch) || return $?
    _gh_deploy_archive_binary unpackerr Unpackerr/unpackerr "$CHECK_UPDATE_RELEASE" /opt/unpackerr/unpackerr \
      "unpackerr_*_linux_${arch}.tar.gz" unpackerr || return $?
    msg_info "Restarting Unpackerr Service"
    $STD systemctl restart unpackerr.service || return $?
    msg_ok "Updated Unpackerr"
  else
    status=$?
    [[ "$status" == 1 ]] || return "$status"
  fi
}

# shellcheck disable=SC1090
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "unpackerr" -- "$@"
