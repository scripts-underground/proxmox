#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2021-2026 community-scripts ORG
# Author: MickLesk (CanbiZ)
# Author: Alex Indigo (alexindigo)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://github.com/arp242/goatcounter

APP="GoatCounter"
var_tags="${var_tags:-analytics;privacy}"
var_cpu="${var_cpu:-1}"
var_ram="${var_ram:-512}"
var_disk="${var_disk:-2}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"
var_lxc_domain="${var_lxc_domain:-}"
var_lxc_admin_email="${var_lxc_admin_email:-admin@goatcounter.localhost}"

function install_script() {
  local domain="$var_lxc_domain" arch
  if [[ -z "$domain" ]] && get_lxc_ip; then domain="${LOCAL_IP:-}"; fi
  if [[ -z "$domain" || "$domain" == *[[:space:][:cntrl:]/:?#@]* ]]; then
    msg_error "Set var_lxc_domain to a DNS hostname (required for IPv6-only installs) or an IPv4 address, without a scheme or port"
    return 65
  fi
  arch=$(get_system_arch) || return $?

  msg_info "Preparing GoatCounter"
  $STD apt install -y openssl
  if ! id -u goatcounter > /dev/null 2>&1; then
    useradd --system --user-group --home-dir /var/lib/goatcounter --shell /usr/sbin/nologin goatcounter
  fi
  install -d -m 0750 -o goatcounter -g goatcounter /var/lib/goatcounter /var/lib/goatcounter/tmp
  install -d -m 0750 /etc/goatcounter
  install -d -m 0755 /opt/goatcounter
  fetch_and_deploy_gh_release goatcounter arp242/goatcounter singlefile latest \
    /opt/goatcounter "goatcounter-v*-linux-${arch}.gz"
  msg_ok "Prepared GoatCounter"

  msg_info "Creating GoatCounter Site and Initial Login"
  (
    set +x
    umask 077
    local password status
    password=$(generate_password 24) || exit $?
    # Keep all native provisioning output out of both verbose and quiet logs.
    GOATCOUNTER_USER_PASSWORD="$password" TMPDIR=/var/lib/goatcounter/tmp \
      runuser -u goatcounter -- /opt/goatcounter/goatcounter db create site -createdb \
      -db sqlite+/var/lib/goatcounter/db.sqlite3 -vhost "$domain" \
      -user.email "$var_lxc_admin_email" > /dev/null 2>&1 || {
      status=$?
      msg_error "GoatCounter site creation failed (status=$status); check the site hostname and administrator email"
      exit "$status"
    }
    install -m 0600 /dev/null /etc/goatcounter/credentials || exit $?
    printf 'DOMAIN=%q\nEMAIL=%q\nPASSWORD=%q\n' "$domain" "$var_lxc_admin_email" "$password" \
      > /etc/goatcounter/credentials
  ) || return $?
  msg_ok "Created GoatCounter Site and Initial Login"

  msg_info "Creating GoatCounter Service"
  install -m 0640 /dev/null /etc/goatcounter/goatcounter.env
  cat > /etc/goatcounter/goatcounter.env << 'EOF'
GOATCOUNTER_DB=sqlite+/var/lib/goatcounter/db.sqlite3
GOATCOUNTER_LISTEN=:80
GOATCOUNTER_TLS=http
GOATCOUNTER_AUTOMIGRATE=true
TMPDIR=/var/lib/goatcounter/tmp
EOF
  cat > /etc/systemd/system/goatcounter.service << 'EOF'
[Unit]
Description=GoatCounter Service
After=network.target

[Service]
Type=simple
User=goatcounter
Group=goatcounter
WorkingDirectory=/var/lib/goatcounter
EnvironmentFile=/etc/goatcounter/goatcounter.env
ExecStart=/opt/goatcounter/goatcounter serve
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
Restart=on-failure
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF
  systemctl enable -q --now goatcounter.service
  msg_ok "Created GoatCounter Service"
}

function post_install_script() {
  echo -e "${INFO}${YW}GoatCounter dashboard:${CL}"
  echo -e "${TAB}${GATEWAY}${BGN}http://${var_lxc_domain:-$IP}/${CL}"
  echo -e "${INFO}${YW}Initial login (inside the container):${CL} /etc/goatcounter/credentials"
  echo -e "${INFO}${YW}Settings (inside the container):${CL} /etc/goatcounter/goatcounter.env"
}

function update_script() {
  header_info
  check_container_storage
  check_container_resources

  if [[ ! -x /opt/goatcounter/goatcounter || ! -f /etc/goatcounter/goatcounter.env ||
    ! -f /etc/systemd/system/goatcounter.service || ! -d /var/lib/goatcounter ]]; then
    msg_error "No complete ${APP} installation found"
    return 1
  fi

  local arch status
  if check_for_gh_release goatcounter arp242/goatcounter; then
    arch=$(get_system_arch) || return $?
    fetch_and_deploy_gh_release goatcounter arp242/goatcounter singlefile "$CHECK_UPDATE_RELEASE" \
      /opt/goatcounter "goatcounter-v*-linux-${arch}.gz" || return $?
    msg_info "Restarting GoatCounter Service"
    systemctl restart goatcounter.service || return $?
    msg_ok "Updated GoatCounter"
  else
    status=$?
    [[ "$status" == 1 ]] || return "$status"
  fi
}

# shellcheck disable=SC1090
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "goatcounter" -- "$@"
