#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Sourced by lxc.bootstrap — never executed directly
# Copyright (c) 2021-2026 community-scripts ORG
# Author: MickLesk (CanbiZ)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://gitlab.com/storyteller-platform/storyteller

# shellcheck disable=SC2034
# Read by the framework - shellcheck cannot see the caller
APP="Storyteller"
var_tags="${var_tags:-media;ebook;audiobook}"
var_cpu="${var_cpu:-4}"
var_ram="${var_ram:-10240}"
var_disk="${var_disk:-20}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"

storyteller_dependencies() {
  msg_info "Installing Dependencies"
  $STD apt install -y \
    build-essential \
    cmake \
    git \
    pkg-config \
    libsqlite3-dev \
    sqlite3 \
    python3-setuptools \
    argon2 \
    ffmpeg \
    libcurl4t64 \
    libxml2 \
    lsof \
    procps || return $?
  msg_ok "Installed Dependencies"
  # corepack brings the yarn command; npm refuses a second package that owns it.
  NODE_VERSION="24" NODE_MODULE="corepack" setup_nodejs
}

# Follows upstream's Dockerfile: build the workspace, then place the files Next.js
# does not trace next to its standalone server.
storyteller_build() (
  local web=/opt/storyteller/applications/web arch platform standalone runtime path
  standalone="$web/.next/standalone" runtime="$web/.next/standalone/applications/web"
  cd /opt/storyteller || return $?
  if [[ ! -f "$web/package.json" ]]; then
    msg_error "Unsupported Storyteller source layout: $web is missing"
    return 252
  fi
  arch=$(get_system_arch) || return $?
  case "$arch" in
    amd64) platform=linux-x64 ;;
    arm64) platform=linux-arm64 ;;
    *) return 65 ;;
  esac
  export CI=1 COREPACK_ENABLE_DOWNLOAD_PROMPT=0 NEXT_TELEMETRY_DISABLED=1
  export SQLITE_NATIVE_BINDING=/opt/storyteller/node_modules/better-sqlite3/build/Release/better_sqlite3.node
  cp -a docker-scripts/. scripts/ || return $?
  $STD corepack yarn install --immutable || return $?
  export NODE_ENV=production
  $STD corepack yarn workspaces foreach -Rpt --from @storyteller-platform/web --exclude @storyteller-platform/eslint run build || return $?

  mkdir -p "$runtime/.next/cache" "$runtime/sqlite" "$runtime/work-dist/@storyteller-platform/align/prebuilds" "$standalone/node_modules" || return $?
  for path in public .next/static migrations work-dist file-write-dist; do
    cp -rT "$web/$path" "$runtime/$path" || return $?
  done
  cp "$web/sqlite/uuid.c.so" "$runtime/sqlite/" || return $?
  cp -rT scripts "$runtime/scripts" || return $?
  cp -rT "libraries/align/prebuilds/$platform" "$runtime/work-dist/@storyteller-platform/align/prebuilds/$platform" || return $?
  cp node_modules/@echogarden/icu-segmentation-wasm/wasm/*.wasm "$runtime/work-dist/" || return $?
  for path in @parcel kuromoji; do
    cp -rT "node_modules/$path" "$standalone/node_modules/$path" || return $?
  done
  ln -sfn /opt/storyteller/.env "$runtime/.env" || return $?

  # Whisper binaries and the default model live in ~/.local/share/ghost-story.
  $STD node libraries/ghost-story/dist/cli/bin.js install binary "$platform-cpu" || return $?
  if [[ "$arch" == amd64 ]]; then $STD node libraries/ghost-story/dist/cli/bin.js install binary linux-x64-cpu-legacy || return $?; fi
  $STD node libraries/ghost-story/dist/cli/bin.js install model tiny.en
)

storyteller_unit() {
  local standalone=/opt/storyteller/applications/web/.next/standalone
  cat << EOF
[Unit]
Description=Storyteller
After=network.target

[Service]
Type=simple
User=root
WorkingDirectory=$standalone/applications/web
Environment=HOME=/root
Environment=SQLITE_NATIVE_BINDING=$standalone/node_modules/better-sqlite3/build/Release/better_sqlite3.node
Environment=ERROR_ALIGN_NATIVE_BINDING=$standalone/applications/web/work-dist/@storyteller-platform/align/
Environment=STORYTELLER_WORKER=worker.mjs
Environment=STORYTELLER_FILE_WRITE_WORKER=fileWriteWorker.mjs
EnvironmentFile=/opt/storyteller/.env
ExecStart=/usr/bin/node --enable-source-maps server.js
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
}

storyteller_write_service() {
  storyteller_unit > /etc/systemd/system/storyteller.service || return $?
  systemctl daemon-reload
}

# The exact unit from older versions of this script. Upstream moved the app from
# web/ to applications/web/ in web-v2.14.9.
storyteller_has_old_unit() {
  cmp -s - /etc/systemd/system/storyteller.service << EOF
[Unit]
Description=Storyteller
After=network.target

[Service]
Type=simple
User=root
WorkingDirectory=/opt/storyteller/web/.next/standalone/web
EnvironmentFile=/opt/storyteller/.env
ExecStart=/usr/bin/node --enable-source-maps server.js
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
}

# A unit with the operator's own changes is never replaced, only reported.
storyteller_update_service() {
  if storyteller_has_old_unit; then
    storyteller_write_service
  elif grep -qs '^WorkingDirectory=/opt/storyteller/web/' /etc/systemd/system/storyteller.service; then
    msg_warn "storyteller.service has your own changes and still runs the old version in /opt/storyteller/web. Merge your changes into the unit below, then run: systemctl daemon-reload && systemctl restart storyteller"
    storyteller_unit
  fi
}

# Only the hooks and var_lxc_* context enter the cold bundles.
var_lxc_storyteller_recipe=$(declare -f storyteller_dependencies storyteller_build storyteller_unit storyteller_write_service storyteller_has_old_unit storyteller_update_service)

function install_script() {
  # shellcheck disable=SC1091
  source /dev/stdin <<< "$var_lxc_storyteller_recipe" || return $?
  storyteller_dependencies || return $?

  READIUM_ARCH=$(uname -m)
  [[ "$READIUM_ARCH" == "aarch64" ]] && READIUM_ARCH="arm64"
  fetch_and_deploy_gh_release "readium" "readium/cli" "prebuild" "latest" "/opt/readium" "readium_linux_${READIUM_ARCH}.tar.gz"
  ln -sf /opt/readium/readium /usr/local/bin/readium

  fetch_and_deploy_gl_release "storyteller" "storyteller-platform/storyteller" "tarball" "latest" "/opt/storyteller" "" "web-v2"

  msg_info "Setting up Storyteller"
  mkdir -p /opt/storyteller/data
  if [[ ! -f /opt/storyteller/.env ]]; then
    STORYTELLER_SECRET_KEY=$(openssl rand -base64 32)
    cat << EOF > /opt/storyteller/.env
STORYTELLER_SECRET_KEY=${STORYTELLER_SECRET_KEY}
STORYTELLER_DATA_DIR=/opt/storyteller/data
PORT=8001
HOSTNAME=0.0.0.0
READIUM_PORT=9000
NODE_ENV=production
NEXT_TELEMETRY_DISABLED=1
EOF
    chmod 600 /opt/storyteller/.env
    cat << EOF > ~/storyteller.creds
Storyteller Credentials
=======================
Secret Key: ${STORYTELLER_SECRET_KEY}
EOF
    chmod 600 ~/storyteller.creds
  fi
  msg_ok "Set up Storyteller"

  msg_info "Building Storyteller"
  storyteller_build || return $?
  msg_ok "Built Storyteller"

  msg_info "Creating Service"
  storyteller_write_service || return $?
  systemctl enable -q --now storyteller
  msg_ok "Created Service"
}

function post_install_script() {
  msg_ok "Completed Successfully!\n"
  echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
  echo -e "${INFO}${YW}Access it using the following URL:${CL}"
  echo -e "${GATEWAY}${BGN}http://${IP}:8001${CL}"
  if [[ -f ~/storyteller.creds ]]; then
    echo -e "${INFO}${YW}Default Credentials:${CL}"
    cat ~/storyteller.creds
  fi
}

function update_script() {
  header_info
  check_container_storage
  check_container_resources

  if [[ ! -d /opt/storyteller ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi

  if check_for_gl_release "storyteller" "storyteller-platform/storyteller" "" "" "web-v2"; then
    # shellcheck disable=SC1091
    source /dev/stdin <<< "$var_lxc_storyteller_recipe" || return $?
    storyteller_dependencies || return $?

    msg_info "Stopping Service"
    systemctl stop storyteller
    msg_ok "Stopped Service"

    # The library, database, settings and any other folder the release does not
    # ship stay in place.
    local -a CLEAN_INSTALL_KEEP_PATHS=("${CLEAN_INSTALL_KEEP_PATHS[@]}" .env data)
    CLEAN_INSTALL=1 CLEAN_INSTALL_KEEP_UNKNOWN=1 fetch_and_deploy_gl_release "storyteller" "storyteller-platform/storyteller" "tarball" "$CHECK_UPDATE_RELEASE" "/opt/storyteller" "" "web-v2" || return $?

    msg_info "Rebuilding Storyteller"
    storyteller_build || return $?
    msg_ok "Rebuilt Storyteller"

    msg_info "Starting Service"
    storyteller_update_service || return $?
    systemctl start storyteller
    msg_ok "Started Service"
    msg_ok "Updated successfully!"
  else
    local release_status=$?
    [[ "$release_status" == 1 ]] || return "$release_status"
  fi
  exit
}

# framework bootstrap
# shellcheck disable=SC1090
# Dynamic URL resolved at runtime - shellcheck cannot follow
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "storyteller" -- "$@"
