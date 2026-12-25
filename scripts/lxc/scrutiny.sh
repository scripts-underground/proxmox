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

# Only release-owned runtime files enter the stage; live configuration and data
# never do.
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

# Publishes the executable and frontend of one release together. Any further
# arguments are a command to run once everything is staged, just before
# /opt/scrutiny changes.
scrutiny_install_runtime() {
  local requested_release=$1 stage marker_stage='' status=0 cleanup_status=0
  shift
  stage=$(_tools_stage_dir scrutiny-runtime) || return $?
  scrutiny_prepare_runtime "$stage" "$requested_release" || status=$?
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
  if [[ "$status" == 0 && $# -gt 0 ]]; then "$@" || status=$?; fi
  if [[ "$status" == 0 ]]; then _deploy_replace_contents "$stage/runtime" /opt/scrutiny 0 || status=$?; fi
  if [[ "$status" == 0 ]]; then mv -T -- "$marker_stage" "$HOME/.scrutiny-web" || status=$?; fi
  # From here on the new release is the installed one, even if the cleanup fails.
  if [[ "$status" == 0 ]]; then scrutiny_runtime_committed=1; fi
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
    "https://repos.influxdata.com/influxdata-archive.key" \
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

# The exact configuration from an older version of this script. It names no
# InfluxDB, so Scrutiny could not start with it.
scrutiny_has_old_config() {
  local config=/opt/scrutiny/config/scrutiny.yaml
  [[ -f "$config" && ! -L "$config" ]] || return 1
  cmp -s - "$config" << EOF
version: 1
web:
  listen:
    port: 80
    host: 0.0.0.0
  database:
    location: /opt/scrutiny/config/scrutiny.db
EOF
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
  [[ ! -f "$config" ]] || scrutiny_has_old_config || return 0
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

# Scrutiny itself reads scrutiny.yml only when there is no scrutiny.yaml.
scrutiny_config_path() {
  local config=/opt/scrutiny/config/scrutiny
  if [[ ! -e "$config.yaml" && ! -L "$config.yaml" && (-e "$config.yml" || -L "$config.yml") ]]; then
    printf '%s\n' "$config.yml"
  else
    printf '%s\n' "$config.yaml"
  fi
}

scrutiny_unit() {
  local arguments=$1 dependencies=$2
  cat << EOF
[Unit]
Description=Scrutiny Web UI
After=network.target$dependencies

[Service]
Type=simple
User=root
ExecStart=/opt/scrutiny/scrutiny-web start $arguments
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
}

scrutiny_current_unit() {
  scrutiny_unit "--config $1" $' influxdb.service\nWants=influxdb.service'
}

scrutiny_write_service() {
  local unit=/etc/systemd/system/scrutiny.service config
  config=$(scrutiny_config_path) || return $?
  # An interrupted write must not leave a unit that no longer matches ours.
  scrutiny_current_unit "$config" > "$unit.new" || return $?
  mv -f -- "$unit.new" "$unit" || return $?
  systemctl daemon-reload
}

# The exact units from older versions of this script: the first passed a flag
# Scrutiny never had, the second did not wait for InfluxDB.
scrutiny_has_old_unit() {
  local unit=/etc/systemd/system/scrutiny.service installed
  [[ -f "$unit" ]] || return 1
  installed=$(< "$unit") || return 1
  [[ "$installed" == "$(scrutiny_unit '--port 80' '')" ||
  "$installed" == "$(scrutiny_unit '--config /opt/scrutiny/config/scrutiny.yaml' '')" ]]
}

# Without a configuration of its own, only an install that still runs our own unit
# is ours to set up. A changed unit or a drop-in may configure Scrutiny some other way.
scrutiny_needs_setup() {
  local unit=/etc/systemd/system/scrutiny.service config
  config=$(scrutiny_config_path) || return 1
  [[ ! -e "$unit.d" ]] || return 1
  if [[ -e "$config" || -L "$config" ]]; then scrutiny_has_old_config || return 1; fi
  scrutiny_has_old_unit || [[ -f "$unit" && "$(< "$unit")" == "$(scrutiny_current_unit "$config")" ]]
}

scrutiny_is_incomplete() {
  [[ ! -x /opt/scrutiny/scrutiny-web || ! -s /opt/scrutiny/web/index.html ]] ||
    scrutiny_has_old_unit || scrutiny_needs_setup
}

# Fingerprint of the files a release replaces. "-T /dev/null" allows none at all.
scrutiny_runtime_state() (
  set -o pipefail
  local path
  local -a paths=()
  for path in /opt/scrutiny/scrutiny-web* /opt/scrutiny/web; do
    if [[ -e "$path" || -L "$path" ]]; then paths+=("$path"); fi
  done
  tar -P --sort=name --mtime=@0 -cf - -T /dev/null -- "${paths[@]}" | sha256sum
)

# After a failure, a service that was running starts again only on its old files or
# on the completed new release.
scrutiny_update_runtime() {
  local requested_release=$1 before='' after status=0 scrutiny_runtime_committed=0
  if systemctl is-active --quiet scrutiny; then before=$(scrutiny_runtime_state) || return $?; fi
  scrutiny_install_runtime "$requested_release" systemctl stop scrutiny || status=$?
  if [[ "$status" != 0 && -n "$before" ]] && ! systemctl is-active --quiet scrutiny; then
    if [[ "$scrutiny_runtime_committed" == 1 ]] || { after=$(scrutiny_runtime_state) && [[ "$after" == "$before" ]]; }; then
      systemctl start scrutiny || msg_error "Unable to restart Scrutiny"
    else
      msg_error "The previous Scrutiny files are not intact; service left stopped"
    fi
  fi
  return "$status"
}

# Only the hooks and var_lxc_* context enter the cold bundles.
var_lxc_scrutiny_recipe=$(declare -f scrutiny_prepare_runtime scrutiny_install_runtime scrutiny_install_influxdb scrutiny_has_old_config scrutiny_configure_fresh scrutiny_config_path scrutiny_unit scrutiny_current_unit scrutiny_write_service scrutiny_has_old_unit scrutiny_needs_setup scrutiny_is_incomplete scrutiny_runtime_state scrutiny_update_runtime)

function install_script() {
  # shellcheck disable=SC1091
  source /dev/stdin <<< "$var_lxc_scrutiny_recipe" || return $?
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
  scrutiny_write_service || return $?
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

  # shellcheck disable=SC1091
  source /dev/stdin <<< "$var_lxc_scrutiny_recipe" || return $?
  local requested_release
  requested_release=$(_app_release_version "$APP" latest) || return $?
  # Older versions of this script left installs without the frontend, InfluxDB or
  # configuration. Finish those even when the release itself is current.
  # shellcheck disable=SC2034  # read by check_for_gh_release
  if scrutiny_is_incomplete; then local UPDATE_FORCE=1; fi
  if check_for_gh_release "scrutiny-web" "$var_lxc_git_repo" "$requested_release"; then
    if scrutiny_needs_setup; then
      msg_info "Installing Scrutiny Dependencies"
      scrutiny_install_influxdb || return $?
      # InfluxDB goes first: once a new configuration exists, a retry leaves both alone.
      systemctl enable -q --now influxdb || return $?
      msg_ok "Installed Scrutiny Dependencies"

      msg_info "Configuring Scrutiny"
      scrutiny_configure_fresh || return $?
      msg_ok "Configured Scrutiny"
    fi
    if scrutiny_has_old_unit; then scrutiny_write_service || return $?; fi

    msg_info "Updating ${APP}"
    scrutiny_update_runtime "$CHECK_UPDATE_RELEASE" || return $?
    systemctl start scrutiny || return $?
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
