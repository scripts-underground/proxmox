#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2155
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"
# Sourced by lxc.bootstrap — never executed directly
# Copyright (c) 2021-2026 community-scripts ORG
# Author: tteck (tteckster)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://gethomepage.dev/
APP="Homepage"
var_tags="${var_tags:-dashboard}"
var_cpu="${var_cpu:-2}"
var_ram="${var_ram:-4096}"
var_disk="${var_disk:-6}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"

function install_script() {
  msg_info "Installing Dependencies"
  $STD apt install -y jq
  msg_ok "Installed Dependencies"

  NODE_VERSION="22" NODE_MODULE="pnpm@latest" setup_nodejs

  RELEASE=$(get_latest_github_release "gethomepage/homepage")
  fetch_and_deploy_gh_release "homepage" "gethomepage/homepage" "tarball"

  msg_info "Installing Homepage (Patience)"
  mkdir -p /opt/homepage/config
  cd /opt/homepage || exit
  cp /opt/homepage/src/skeleton/* /opt/homepage/config
  echo 'onlyBuiltDependencies=*' >> .npmrc
  $STD pnpm install
  export NEXT_PUBLIC_VERSION="v$RELEASE"
  export NEXT_PUBLIC_REVISION="source"
  export NEXT_PUBLIC_BUILDTIME=$(curl -fsSL https://api.github.com/repos/gethomepage/homepage/releases/latest | jq -r '.published_at')
  export NEXT_TELEMETRY_DISABLED=1
  $STD pnpm build
  LOCAL_IP=$(hostname -I | awk '{print $1}')
  echo "HOMEPAGE_ALLOWED_HOSTS=localhost:3000,${LOCAL_IP}:3000" > /opt/homepage/.env
  msg_ok "Installed Homepage"

  msg_info "Creating Service"
  cat << EOF > /etc/systemd/system/homepage.service
[Unit]
Description=Homepage
After=network.target
StartLimitIntervalSec=0

[Service]
Type=simple
Restart=always
RestartSec=1
User=root
WorkingDirectory=/opt/homepage/
ExecStart=pnpm start

[Install]
WantedBy=multi-user.target
EOF
  systemctl enable -q --now homepage
  msg_ok "Created Service"
}

function post_install_script() {
  msg_ok "Completed Successfully!\n"
  echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
  echo -e "${INFO}${YW} Access it using the following URL:${CL}"
  echo -e "${TAB}${GATEWAY}${BGN}http://${IP}:3000${CL}"
}

function update_script() {
  homepage_deploy_selected_release() {
    local _homepage_selected="$1" _homepage_stage _homepage_version _homepage_published
    local _homepage_status=0 _homepage_cleanup_status=0
    local -n _homepage_version_out="$2" _homepage_published_out="$3"
    _homepage_version_out=""
    _homepage_published_out=""

    _homepage_stage=$(_tools_stage_dir homepage-release) || return $?
    local -a CLEAN_INSTALL_KEEP_PATHS=(.env config public/images public/icons)
    CLEAN_INSTALL=1 fetch_and_deploy_gh_release "homepage" "gethomepage/homepage" "tarball" \
      "$_homepage_selected" /opt/homepage '' '' "$_homepage_stage/release.json" || _homepage_status=$?
    if [[ "$_homepage_status" == 0 ]]; then
      # Read as text: jq versions disagree on the exit status for a broken document.
      _homepage_published=$(jq -Rser --arg selected "$_homepage_selected" '
        fromjson?
        | select(type == "object")
        | select(.tag_name | type == "string")
        | select(.tag_name == $selected)
        | select(.published_at | type == "string" and length > 0)
        | .published_at
      ' "$_homepage_stage/release.json") || _homepage_status=$?
    fi
    if [[ "$_homepage_status" == 0 ]]; then
      _homepage_version=$(_gh_version_from_tag "$_homepage_selected") || _homepage_status=$?
    fi
    _deploy_remove_owned_trees "$_homepage_stage" || _homepage_cleanup_status=$?
    if [[ "$_homepage_cleanup_status" != 0 ]]; then
      msg_error "Homepage release metadata cleanup failed; retained at $_homepage_stage" || true
    fi
    [[ "$_homepage_status" == 0 ]] || return "$_homepage_status"
    [[ "$_homepage_cleanup_status" == 0 ]] || return "$_homepage_cleanup_status"
    _homepage_version_out="$_homepage_version"
    _homepage_published_out="$_homepage_published"
    return 0
  }

  header_info
  check_container_storage
  check_container_resources
  if [[ ! -d /opt/homepage ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi

  NODE_VERSION="22" NODE_MODULE="pnpm@latest" setup_nodejs
  ensure_dependencies jq

  if check_for_gh_release "homepage" "gethomepage/homepage"; then
    local homepage_release="$CHECK_UPDATE_RELEASE" homepage_version="" homepage_published_at=""
    msg_info "Stopping service"
    systemctl stop homepage
    msg_ok "Stopped service"

    homepage_deploy_selected_release "$homepage_release" homepage_version homepage_published_at || return $?

    msg_info "Updating Homepage (Patience)"
    cd /opt/homepage || exit
    echo 'onlyBuiltDependencies=*' >> .npmrc
    $STD pnpm install
    $STD pnpm update --no-save caniuse-lite
    export NEXT_PUBLIC_VERSION="v$homepage_version"
    export NEXT_PUBLIC_REVISION="source"
    export NEXT_PUBLIC_BUILDTIME="$homepage_published_at"
    export NEXT_TELEMETRY_DISABLED=1
    $STD pnpm build
    msg_ok "Updated Homepage"

    msg_info "Starting service"
    systemctl start homepage
    msg_ok "Started service"
    msg_ok "Updated successfully!"
  else
    local release_status=$?
    [[ "$release_status" == 1 ]] || return "$release_status"
  fi
  exit
}

# shellcheck disable=SC1090
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "homepage" -- "$@"
