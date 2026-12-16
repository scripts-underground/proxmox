#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2021-2026 community-scripts ORG
# Author: MickLesk (CanbiZ)
# Author: Alex Indigo (alexindigo)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://www.haproxy.org/

# shellcheck disable=SC2034
APP="HAProxy"
var_tags="${var_tags:-network;proxy}"
var_cpu="${var_cpu:-1}"
var_ram="${var_ram:-512}"
var_disk="${var_disk:-4}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"

function install_script() {
  msg_info "Installing ${APP}"
  $STD apt install -y haproxy openssl || return $?
  msg_ok "Installed ${APP}"

  msg_info "Configuring ${APP}"
  local config=/etc/haproxy/haproxy.cfg
  (
    # The framework can enable Bash tracing for diagnostics.
    set +x
    umask 077
    local stats_password
    stats_password=$(generate_password 24) || exit $?
    install -o root -g root -m 0600 /dev/null "$config" || exit $?
    cat << EOF > "$config"
global
  log /dev/log local0
  chroot /var/lib/haproxy
  user haproxy
  group haproxy
  daemon
  ssl-default-bind-options ssl-min-ver TLSv1.2 no-tls-tickets

defaults
  log global
  mode http
  option httplog
  option dontlognull
  timeout connect 5s
  timeout client 50s
  timeout server 50s
  errorfile 400 /etc/haproxy/errors/400.http
  errorfile 403 /etc/haproxy/errors/403.http
  errorfile 408 /etc/haproxy/errors/408.http
  errorfile 500 /etc/haproxy/errors/500.http
  errorfile 502 /etc/haproxy/errors/502.http
  errorfile 503 /etc/haproxy/errors/503.http
  errorfile 504 /etc/haproxy/errors/504.http

listen stats
  bind *:80
  stats enable
  stats uri /
  stats refresh 10s
  stats auth admin:${stats_password}

# Move the stats listener off port 80 before using this frontend.
# Replace the example server addresses with your own backends.
# frontend http_in
#   bind *:80
#   default_backend servers
#
# backend servers
#   balance roundrobin
#   server web1 192.168.1.10:80 check
#   server web2 192.168.1.11:80 check
EOF
  ) || return $?
  $STD haproxy -c -f "$config" || return $?
  systemctl enable -q haproxy || return $?
  systemctl restart haproxy || return $?
  msg_ok "Configured ${APP}"
}

function post_install_script() {
  msg_ok "Completed successfully!\n"
  echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
  echo -e "${INFO}${YW}Read-only statistics page:${CL}"
  echo -e "${GATEWAY}${BGN}http://${IP}${CL}"
  echo -e "${INFO}${YW}The stats login is in /etc/haproxy/haproxy.cfg inside the container (root only).${CL}"
}

function update_script() {
  header_info
  check_container_storage
  check_container_resources || return $?

  local config=/etc/haproxy/haproxy.cfg
  if [[ ! -f "$config" ]] || ! is_package_installed haproxy; then
    msg_error "No ${APP} installation found"
    return 1
  fi

  msg_info "Validating existing ${APP} configuration"
  $STD haproxy -c -f "$config" || return $?
  msg_ok "Validated existing configuration"

  msg_info "Updating ${APP}"
  $STD apt -o APT::Update::Error-Mode=any update || return $?
  DEBIAN_FRONTEND=noninteractive $STD apt -o Dpkg::Options::="--force-confold" install -y --only-upgrade haproxy || return $?
  $STD haproxy -c -f "$config" || return $?
  systemctl restart haproxy || return $?
  msg_ok "Updated ${APP}"
}

# shellcheck disable=SC1090
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "haproxy" -- "$@"
