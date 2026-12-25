#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2026 scripts-underground.org
# Author: Alex Indigo (alexindigo)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://github.com/AnalogJ/scrutiny

# shellcheck disable=SC2034
APP="Scrutiny"
var_tags="${var_tags:-monitoring;smart}"
var_cpu="${var_cpu:-1}"
var_ram="${var_ram:-1024}"
var_disk="${var_disk:-4}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"
var_lxc_git_repo="${var_lxc_git_repo:-AnalogJ/scrutiny}"

function install_script() {
  # Hook-local helpers travel with cold install bundles. Only release-owned
  # runtime bytes enter this projection; live configuration/data never do.
  scrutiny_prepare_runtime() {
    local stage=$1 requested_release=$2 architecture raw_tag
    # shellcheck disable=SC2034  # read by the deploy helpers called below
    local CLEAN_INSTALL=0
    architecture=$(get_system_arch) || return $?
    [[ "$architecture" == amd64 || "$architecture" == arm64 ]] || return 65
    mkdir -p -- "$stage/home" "$stage/runtime" || return $?
    HOME="$stage/home" USE_ORIGINAL_FILENAME=true fetch_and_deploy_gh_release \
      "scrutiny-web" "$var_lxc_git_repo" singlefile "$requested_release" \
      "$stage/runtime" "scrutiny-web-linux-${architecture}" '' "$stage/selected.json" || return $?
    raw_tag=$(jq -er '.tag_name | select(type == "string" and length > 0)' "$stage/selected.json") || return $?
    HOME="$stage/home" fetch_and_deploy_gh_release \
      "scrutiny-frontend" "$var_lxc_git_repo" prebuild "$raw_tag" \
      "$stage/runtime/web" "scrutiny-web-frontend.tar.gz" || return $?
    if [[ ! -f "$stage/runtime/scrutiny-web-linux-${architecture}" ||
      ! -s "$stage/runtime/scrutiny-web-linux-${architecture}" || -L "$stage/runtime/scrutiny-web-linux-${architecture}" ||
      ! -f "$stage/runtime/web/index.html" || ! -s "$stage/runtime/web/index.html" || -L "$stage/runtime/web/index.html" ]]; then
      msg_error "Incomplete Scrutiny executable/frontend runtime"
      return 252
    fi
    ln -s "scrutiny-web-linux-${architecture}" "$stage/runtime/scrutiny-web" || return $?
  }

  scrutiny_install_runtime() {
    local requested_release=$1 stage marker_stage='' status=0 cleanup_status=0
    stage=$(_tools_stage_dir scrutiny-runtime) || return $?
    scrutiny_prepare_runtime "$stage" "$requested_release" || status=$?
    if [[ "$status" == 0 ]]; then
      _deploy_replace_contents "$stage/runtime" /opt/scrutiny 0 || status=$?
    fi
    if [[ "$status" == 0 ]]; then
      if [[ ! -f "$stage/home/.scrutiny-web" || ! -s "$stage/home/.scrutiny-web" || -L "$stage/home/.scrutiny-web" ]]; then
        msg_error "Missing completed Scrutiny release marker"
        status=252
      else
        marker_stage=$(mktemp "$HOME/.scrutiny-marker.XXXXXXXX") || status=$?
      fi
    fi
    if [[ "$status" == 0 ]]; then cp -- "$stage/home/.scrutiny-web" "$marker_stage" || status=$?; fi
    if [[ "$status" == 0 && ! -s "$marker_stage" ]]; then status=252; fi
    if [[ "$status" == 0 ]]; then mv -T -- "$marker_stage" "$HOME/.scrutiny-web" || status=$?; fi
    if [[ -n "$marker_stage" ]]; then
      rm -f -- "$marker_stage" || {
        cleanup_status=$?
        msg_error "Scrutiny marker stage retained at $marker_stage"
      }
    fi
    _deploy_remove_owned_trees "$stage" || {
      cleanup_status=$?
      msg_error "Scrutiny runtime stage retained at $stage"
    }
    [[ "$status" == 0 ]] || return "$status"
    return "$cleanup_status"
  }

  scrutiny_install_influxdb() {
    local version status
    setup_deb822_repo \
      "influxdb" \
      "https://repos.influxdata.com/influxdb2.key" \
      "https://repos.influxdata.com/debian" \
      "stable" \
      "main" || return $?
    $STD apt install -y influxdb2 openssl || return $?
    version=$(dpkg-query -W -f='${Version}' influxdb2) || {
      status=$?
      msg_error "Cannot determine installed InfluxDB2 version; Scrutiny requires 2.8.0 or newer"
      return "$status"
    }
    if [[ -z "$version" ]] || ! dpkg --compare-versions "$version" ge 2.8.0; then
      msg_error "Scrutiny requires installed InfluxDB2 2.8.0 or newer"
      return 65
    fi
  }

  scrutiny_configure_fresh() {
    local -
    set +x
    local config=/opt/scrutiny/config/scrutiny.yaml stage password token status=0 cleanup_status=0
    if [[ -L "$config" || (-e "$config" && ! -f "$config") ]]; then
      msg_error "Expected regular Scrutiny configuration: $config"
      return 65
    fi
    # A retry must retain the original token, password, bytes and mode.
    [[ ! -f "$config" ]] || return 0
    mkdir -p -- /opt/scrutiny/config || return $?
    password=$(openssl rand -hex 32) || return $?
    [[ "$password" =~ ^[0-9a-f]{64}$ ]] || return 65
    token=$(openssl rand -hex 64) || return $?
    [[ "$token" =~ ^[0-9a-f]{128}$ ]] || return 65
    stage=$(mktemp /opt/scrutiny/config/.scrutiny.yaml.XXXXXXXX) || return $?
    cat << EOF > "$stage" || status=$?
version: 1
web:
  listen:
    port: 80
    host: 0.0.0.0
  database:
    location: /opt/scrutiny/config/scrutiny.db
  src:
    frontend:
      path: /opt/scrutiny/web
  influxdb:
    scheme: http
    host: localhost
    port: 8086
    org: scrutiny
    bucket: metrics
    init_username: admin
    init_password: "${password}"
    token: "${token}"
EOF
    if [[ "$status" == 0 ]]; then chmod 0600 "$stage" || status=$?; fi
    if [[ "$status" == 0 ]]; then mv -T -- "$stage" "$config" || status=$?; fi
    rm -f -- "$stage" || {
      cleanup_status=$?
      msg_error "Scrutiny configuration stage retained at $stage"
    }
    [[ "$status" == 0 ]] || return "$status"
    return "$cleanup_status"
  }

  local requested_release
  requested_release=$(_app_release_version "$APP" latest) || return $?
  msg_info "Installing Scrutiny Dependencies"
  scrutiny_install_influxdb || return $?
  msg_ok "Installed Scrutiny Dependencies"

  msg_info "Installing Scrutiny"
  scrutiny_install_runtime "$requested_release" || return $?
  msg_ok "Installed Scrutiny"

  msg_info "Configuring Scrutiny"
  scrutiny_configure_fresh || return $?
  msg_ok "Configured Scrutiny"

  msg_info "Creating Service"
  cat << EOF > /etc/systemd/system/scrutiny.service || return $?
[Unit]
Description=Scrutiny Web UI
After=network.target influxdb.service
Wants=influxdb.service

[Service]
Type=simple
User=root
ExecStart=/opt/scrutiny/scrutiny-web start --config /opt/scrutiny/config/scrutiny.yaml
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload || return $?
  systemctl enable -q --now influxdb || return $?
  systemctl enable -q --now scrutiny || return $?
  msg_ok "Created Service"
}

function post_install_script() {
  msg_ok "Completed successfully!\n"
  echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
  echo -e "${INFO}${YW}Access it using the following URL:${CL}"
  echo -e "${GATEWAY}${BGN}http://${IP}${CL}"
  echo -e "${INFO}${YW}Install the separate PVE Scrutiny Collector on the machine that owns the disks:${CL}"
  echo -e "${INFO}${YW}https://scripts-underground.org/pve/scrutiny-collector/${CL}"
  echo -e "${INFO}${YW}Script: ${REPO_BASE}/scripts/pve/scrutiny-collector.sh${CL}"
  echo -e "${INFO}${YW}Use var_collector_api_endpoint=http://${IP}/ for its initial dashboard endpoint.${CL}"
}

function update_script() {
  render_header
  check_container_storage
  check_container_resources

  if [[ ! -d /opt/scrutiny ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi

  local requested_release
  requested_release=$(_app_release_version "$APP" latest) || return $?
  if check_for_gh_release "scrutiny-web" "$var_lxc_git_repo" "$requested_release"; then
    msg_info "Updating ${APP}"
    local SYS_ARCH
    SYS_ARCH=$(get_system_arch) || return $?
    [[ "$SYS_ARCH" == amd64 || "$SYS_ARCH" == arm64 ]] || return 65
    systemctl stop scrutiny
    USE_ORIGINAL_FILENAME=true fetch_and_deploy_gh_release "scrutiny-web" "$var_lxc_git_repo" "singlefile" "$CHECK_UPDATE_RELEASE" "/opt/scrutiny" "scrutiny-web-linux-${SYS_ARCH}" || return $?
    ln -sf "/opt/scrutiny/scrutiny-web-linux-${SYS_ARCH}" /opt/scrutiny/scrutiny-web || return $?
    systemctl start scrutiny
    msg_ok "Updated successfully!"
  else
    local release_status=$?
    [[ "$release_status" == 1 ]] || return "$release_status"
  fi
  exit
}

# framework bootstrap
# shellcheck disable=SC1090
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "scrutiny" -- "$@"
