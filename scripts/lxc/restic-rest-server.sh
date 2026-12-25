#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2026 scripts-underground.org
# Author: Alex Indigo (alexindigo)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://github.com/restic/rest-server

# shellcheck disable=SC2034
APP="Restic REST Server"
var_tags="${var_tags:-backup}"
var_cpu="${var_cpu:-1}"
var_ram="${var_ram:-512}"
var_disk="${var_disk:-8}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"
var_lxc_git_repo="${var_lxc_git_repo:-restic/rest-server}"

function install_script() {
  # Nested so the cold install bundle carries the complete credential owner.
  rest_server_provision_credentials() (
    set +x
    set +a
    umask 077
    local account=/opt/rest-server/data/.htpasswd credentials=/root/rest-server.creds
    local account_stage='' credentials_stage='' password='' step='' status=0 published=0
    export -n password

    rest_server_credentials_cleanup() {
      local result=$? cleanup_status=0
      if [[ -n "$account_stage" ]]; then rm -f -- "$account_stage" || cleanup_status=$?; fi
      if [[ -n "$credentials_stage" ]]; then rm -f -- "$credentials_stage" || cleanup_status=$?; fi
      if [[ "$cleanup_status" != 0 ]]; then
        printf 'Restic REST Server: credential stage cleanup failed (status %s).\n' "$cleanup_status" >&2
        [[ "$result" != 0 ]] || result=$cleanup_status
      fi
      if [[ "$result" != 0 && "$published" == 1 ]]; then
        printf 'Restic REST Server: recovery credentials retained at %s inside the container.\n' "$credentials" >&2
      fi
      exit "$result"
    }
    trap rest_server_credentials_cleanup EXIT

    if [[ -e "$account" || -L "$account" || -e "$credentials" || -L "$credentials" ]]; then
      printf 'Restic REST Server: credentials already exist; use the existing installation/update route. No account was replaced.\n' >&2
      return 65
    fi

    rest_server_credentials_publish() {
      step='password generation'
      password=$(openssl rand -hex 24) || return $?
      [[ "$password" =~ ^[0-9a-f]{48}$ ]] || return 65
      step='credential staging'
      credentials_stage=$(mktemp /root/.rest-server.creds.XXXXXXXX) || return $?
      step='account staging'
      account_stage=$(mktemp /opt/rest-server/data/.htpasswd.XXXXXXXX) || return $?
      step='credential writing'
      printf 'Restic REST Server credentials\nUsername: %s\nPassword: %s\n' admin "$password" > "$credentials_stage" || return $?
      step='bcrypt generation'
      htpasswd -B -i -c "$account_stage" admin <<< "$password" > /dev/null || return $?
      step='credential permissions'
      chown root:root "$credentials_stage" "$account_stage" || return $?
      chmod 0600 "$credentials_stage" "$account_stage" || return $?
      step='bcrypt verification'
      htpasswd -v -i "$account_stage" admin <<< "$password" > /dev/null || return $?
      step='credential publication'
      ln -T -- "$credentials_stage" "$credentials" || return $?
      published=1
      rm -- "$credentials_stage" || return $?
      credentials_stage=''
      step='account publication'
      ln -T -- "$account_stage" "$account" || return $?
      rm -- "$account_stage" || return $?
      account_stage=''
    }
    rest_server_credentials_publish || status=$?
    if [[ "$status" != 0 ]]; then
      printf 'Restic REST Server: %s failed (status %s).\n' "$step" "$status" >&2
    fi
    return "$status"
  )

  local SYS_ARCH requested_release
  requested_release=$(_app_release_version "$APP" latest) || return $?
  SYS_ARCH=$(get_system_arch) || return $?
  [[ "$SYS_ARCH" == amd64 || "$SYS_ARCH" == arm64 ]] || return 65
  msg_info "Installing Dependencies"
  $STD apt install -y apache2-utils || return $?
  msg_ok "Installed Dependencies"

  mkdir -p /opt/rest-server || return $?
  _gh_deploy_archive_binary "rest-server" "$var_lxc_git_repo" "$requested_release" "/opt/rest-server/rest-server" "rest-server_*_linux_${SYS_ARCH}.tar.gz" "rest-server" || return $?
  mkdir -p /opt/rest-server/data || return $?
  rest_server_provision_credentials || return $?

  msg_info "Creating Service"
  cat << EOF > /etc/systemd/system/rest-server.service || return $?
[Unit]
Description=Restic REST Server
After=network.target

[Service]
Type=simple
User=root
ExecStart=/opt/rest-server/rest-server --path /opt/rest-server/data --listen :80
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
  systemctl enable -q --now rest-server || return $?
  msg_ok "Created Service"
}

function post_install_script() {
  msg_ok "Completed successfully!\n"
  echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
  echo -e "${INFO}${YW}The REST API is available at:${CL}"
  echo -e "${GATEWAY}${BGN}http://${IP}${CL}"
  echo -e "${INFO}${YW}HTTP username: admin. Read PASSWORD from /root/rest-server.creds inside the container.${CL}"
  echo -e "${INFO}${YW}Client repository: rest:http://admin:PASSWORD@${IP}/REPOSITORY/${CL}"
  echo -e "${INFO}${YW}The restic repository encryption password is separate from this HTTP login.${CL}"
  echo -e "${INFO}${YW}The login travels over plain HTTP, so use this server only on a trusted network or through an encrypted tunnel.${CL}"
}

function update_script() {
  render_header
  check_container_storage
  check_container_resources

  if [[ ! -f /opt/rest-server/rest-server ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi

  local requested_release
  requested_release=$(_app_release_version "$APP" latest) || return $?
  if check_for_gh_release "rest-server" "$var_lxc_git_repo" "$requested_release"; then
    local SYS_ARCH
    SYS_ARCH=$(get_system_arch) || return $?
    [[ "$SYS_ARCH" == amd64 || "$SYS_ARCH" == arm64 ]] || return 65
    systemctl stop rest-server
    mkdir -p /opt/rest-server || return $?
    _gh_deploy_archive_binary "rest-server" "$var_lxc_git_repo" "$CHECK_UPDATE_RELEASE" "/opt/rest-server/rest-server" "rest-server_*_linux_${SYS_ARCH}.tar.gz" "rest-server" || return $?
    systemctl start rest-server
    msg_ok "Updated successfully!"
  else
    local release_status=$?
    [[ "$release_status" == 1 ]] || return "$release_status"
  fi
  exit
}

# framework bootstrap
# shellcheck disable=SC1090
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "restic-rest-server" -- "$@"
