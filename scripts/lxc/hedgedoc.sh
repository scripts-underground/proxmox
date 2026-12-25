#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2026 scripts-underground.org
# Author: Alex Indigo (alexindigo)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://github.com/hedgedoc/hedgedoc

# shellcheck disable=SC2034
APP="HedgeDoc"
var_tags="${var_tags:-collaboration;markdown}"
var_cpu="${var_cpu:-2}"
var_ram="${var_ram:-2048}"
var_disk="${var_disk:-8}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"
var_lxc_git_repo="${var_lxc_git_repo:-hedgedoc/hedgedoc}"

hedgedoc_dependencies() {
  msg_info "Installing Dependencies"
  $STD apt install -y git curl openssl build-essential python3 || return $?
  msg_ok "Installed Dependencies"
  NODE_VERSION="24" NODE_MODULE="corepack,yarn" setup_nodejs
}

# The published release archive carries the prebuilt frontend, so only the
# production packages are installed here.
hedgedoc_install_packages() (
  cd /opt/hedgedoc || return $?
  if [[ ! -f app.js || ! -d public/build ]]; then
    msg_error "The HedgeDoc release archive has no prebuilt application"
    return 252
  fi
  export COREPACK_ENABLE_DOWNLOAD_PROMPT=0
  $STD corepack yarn workspaces focus --production
)

# Existing configuration is never rewritten. The session secret stays private.
hedgedoc_write_config() (
  local secret
  mkdir -p /opt/hedgedoc/data /opt/hedgedoc/public/uploads || return $?
  [[ ! -e /opt/hedgedoc/config.json && ! -L /opt/hedgedoc/config.json ]] || return 0
  secret=$(openssl rand -hex 64) || return $?
  umask 077
  jq -n --arg secret "$secret" '{production: {
    db: {dialect: "sqlite", storage: "/opt/hedgedoc/data/database.sqlite"},
    uploadsPath: "/opt/hedgedoc/public/uploads",
    sessionSecret: $secret
  }}' > /opt/hedgedoc/.config.json.new || return $?
  mv -f /opt/hedgedoc/.config.json.new /opt/hedgedoc/config.json
)

hedgedoc_write_service() {
  cat << EOF > /etc/systemd/system/hedgedoc.service || return $?
[Unit]
Description=HedgeDoc
After=network.target

[Service]
Type=simple
User=root
WorkingDirectory=/opt/hedgedoc
Environment=NODE_ENV=production
Environment=CMD_PORT=80
ExecStart=/usr/bin/node /opt/hedgedoc/app.js
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
}

# Only the hooks and var_lxc_* context enter the cold bundles.
var_lxc_hedgedoc_recipe=$(declare -f hedgedoc_dependencies hedgedoc_install_packages hedgedoc_write_config hedgedoc_write_service)

function install_script() {
  # shellcheck disable=SC1091
  source /dev/stdin <<< "$var_lxc_hedgedoc_recipe" || return $?
  hedgedoc_dependencies || return $?

  fetch_and_deploy_gh_release "hedgedoc" "$var_lxc_git_repo" "prebuild" "latest" "/opt/hedgedoc" "hedgedoc-*.tar.gz"

  msg_info "Installing HedgeDoc"
  hedgedoc_write_config || return $?
  hedgedoc_install_packages || return $?
  msg_ok "Installed HedgeDoc"

  msg_info "Creating Service"
  hedgedoc_write_service || return $?
  systemctl enable -q --now hedgedoc
  msg_ok "Created Service"
}

function post_install_script() {
  msg_ok "Completed successfully!\n"
  echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
  echo -e "${INFO}${YW}Access it using the following URL:${CL}"
  echo -e "${GATEWAY}${BGN}http://${IP}${CL}"
}

function update_script() {
  header_info
  check_container_storage
  check_container_resources

  if [[ ! -d /opt/hedgedoc ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi

  if check_for_gh_release "hedgedoc" "$var_lxc_git_repo"; then
    # shellcheck disable=SC1091
    source /dev/stdin <<< "$var_lxc_hedgedoc_recipe" || return $?
    hedgedoc_dependencies || return $?

    msg_info "Updating ${APP}"
    systemctl stop hedgedoc
    # Upstream upgrades by extracting the release over the old directory. Nothing
    # is wiped, and the configuration, database and uploads are never replaced.
    local -a CLEAN_INSTALL_KEEP_PATHS=("${CLEAN_INSTALL_KEEP_PATHS[@]}" .env config.json data public/uploads)
    CLEAN_INSTALL=0 fetch_and_deploy_gh_release "hedgedoc" "$var_lxc_git_repo" "prebuild" "$CHECK_UPDATE_RELEASE" "/opt/hedgedoc" "hedgedoc-*.tar.gz" || return $?
    hedgedoc_write_config || return $?
    hedgedoc_install_packages || return $?
    # Earlier installs pointed the service at a Next.js server HedgeDoc never had.
    if grep -q 'node_modules/.bin/next' /etc/systemd/system/hedgedoc.service; then hedgedoc_write_service || return $?; fi
    systemctl start hedgedoc
    msg_ok "Updated successfully!"
  else
    local release_status=$?
    [[ "$release_status" == 1 ]] || return "$release_status"
  fi
  exit
}

# framework bootstrap
# shellcheck disable=SC1090
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "hedgedoc" -- "$@"
