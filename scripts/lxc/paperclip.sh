#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2021-2026 community-scripts ORG
# Author: Fabian Pulch (fpulch)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://github.com/paperclipai/paperclip

# shellcheck disable=SC2034
# Read by the framework - shellcheck cannot see the caller
APP="Paperclip"
var_tags="${var_tags:-ai;automation;developer-tools}"
var_cpu="${var_cpu:-4}"
var_ram="${var_ram:-8192}"
var_disk="${var_disk:-20}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"

function install_script() {
  msg_info "Installing Dependencies"
  $STD apt install -y \
    build-essential \
    git \
    ripgrep
  msg_ok "Installed Dependencies"

  NODE_VERSION="24" NODE_MODULE="corepack" setup_nodejs
  PG_VERSION="17" setup_postgresql
  PG_DB_NAME="paperclip" PG_DB_USER="paperclip" setup_postgresql_db

  fetch_and_deploy_gh_release "paperclip-ai" "paperclipai/paperclip" "tarball"

  msg_info "Building Paperclip"
  cd /opt/paperclip-ai || exit
  export HUSKY=0
  export NODE_OPTIONS="--max-old-space-size=8192"
  local manager dependency_log dependency_rc
  manager=$(jq -er '.packageManager | select(type=="string" and test("^pnpm@[0-9]+\\.[0-9]+\\.[0-9]+"))' package.json) || exit 65
  $STD corepack prepare "$manager" --activate
  dependency_log=$(mktemp) || exit $?
  if _HOST_LOGFILE="$dependency_log" BUILD_LOG="$dependency_log" $STD pnpm install --frozen-lockfile --reporter=ndjson > "$dependency_log" 2>&1; then dependency_rc=0; else dependency_rc=$?; fi
  $STD cat "$dependency_log"
  if [[ "$dependency_rc" != 0 ]]; then
    if [[ "$dependency_rc" == 1 ]] && jq -Rne '[inputs | select(startswith("{")) | fromjson | select(.level=="error")] as $errors | ($errors|length)>0 and all($errors[]; .name=="pnpm" and .code=="ERR_PNPM_OUTDATED_LOCKFILE" and .err.code=="ERR_PNPM_OUTDATED_LOCKFILE")' "$dependency_log" > /dev/null; then
      rm -f -- "$dependency_log"
      $STD pnpm install --no-frozen-lockfile
    else
      rm -f -- "$dependency_log"
      exit "$dependency_rc"
    fi
  else rm -f -- "$dependency_log"; fi
  $STD pnpm build
  unset NODE_OPTIONS
  msg_ok "Built Paperclip"

  msg_info "Installing Agent CLIs"
  $STD npm install -g \
    @anthropic-ai/claude-code@latest \
    @openai/codex@latest
  msg_ok "Installed Agent CLIs"

  msg_info "Configuring Paperclip"
  PAPERCLIP_HOME="/opt/paperclip-data"
  PAPERCLIP_CONFIG="${PAPERCLIP_HOME}/instances/default/config.json"

  mkdir -p /opt/paperclip-data
  mkdir -p /root/.claude /root/.codex
  BETTER_AUTH_SECRET=$(openssl rand -hex 32)
  cat << EOF > /opt/paperclip-ai/.env
DATABASE_URL=postgresql://${PG_DB_USER}:${PG_DB_PASS}@127.0.0.1:5432/${PG_DB_NAME}
HOST=0.0.0.0
PORT=3100
SERVE_UI=true
PAPERCLIP_HOME=${PAPERCLIP_HOME}
PAPERCLIP_CONFIG=${PAPERCLIP_CONFIG}
PAPERCLIP_INSTANCE_ID=default
PAPERCLIP_DEPLOYMENT_MODE=authenticated
PAPERCLIP_DEPLOYMENT_EXPOSURE=private
PAPERCLIP_PUBLIC_URL=http://${LOCAL_IP}:3100
BETTER_AUTH_SECRET=${BETTER_AUTH_SECRET}
EOF
  msg_ok "Configured Paperclip"

  msg_info "Running Database Migrations"
  $STD node --env-file=/opt/paperclip-ai/.env -e 'const r=require("node:child_process").spawnSync("pnpm",["db:migrate"],{stdio:"inherit"});if(r.error)throw r.error;process.exit(r.status??1)'
  msg_ok "Ran Database Migrations"

  msg_info "Bootstrapping Paperclip"
  PAPERCLIP_ONBOARD_LOG=/opt/paperclip-ai/paperclip-onboard.log
  PAPERCLIP_BOOTSTRAP_LOG=/opt/paperclip-ai/paperclip-bootstrap.log

  for PAPERCLIP_ONBOARD_CMD in \
    "pnpm paperclipai onboard --yes --bind lan" \
    "pnpm paperclipai onboard --yes"; do
    rm -f "$PAPERCLIP_ONBOARD_LOG"
    setsid env \
      PAPERCLIP_HOME="$PAPERCLIP_HOME" \
      PAPERCLIP_CONFIG="$PAPERCLIP_CONFIG" \
      bash -c 'cd /opt/paperclip-ai && exec "$@"' _ $PAPERCLIP_ONBOARD_CMD \
      > "$PAPERCLIP_ONBOARD_LOG" 2>&1 &
    PAPERCLIP_ONBOARD_PID=$!
    for _ in {1..60}; do
      if [[ -f "$PAPERCLIP_CONFIG" ]]; then
        break
      fi
      if ! kill -0 "$PAPERCLIP_ONBOARD_PID" 2> /dev/null; then
        break
      fi
      sleep 2
    done
    if kill -0 "$PAPERCLIP_ONBOARD_PID" 2> /dev/null; then
      kill -- -"${PAPERCLIP_ONBOARD_PID}" > /dev/null 2>&1 || true
      wait "$PAPERCLIP_ONBOARD_PID" 2> /dev/null || true
    fi
    [[ -f "$PAPERCLIP_CONFIG" ]] && break
    if ! grep -q "unknown option '--bind'" "$PAPERCLIP_ONBOARD_LOG"; then
      break
    fi
    msg_info "Retrying Paperclip Onboarding"
  done

  if [[ ! -f "$PAPERCLIP_CONFIG" ]]; then
    msg_error "Failed to bootstrap Paperclip"
    exit 1
  fi

  if grep -q 'authenticated' $PAPERCLIP_CONFIG; then
    pnpm paperclipai auth bootstrap-ceo > "$PAPERCLIP_BOOTSTRAP_LOG" 2>&1 || true
    PAPERCLIP_INVITE_URL=$(awk -F'Invite URL: ' '/Invite URL:/ {print $2; exit}' "$PAPERCLIP_BOOTSTRAP_LOG")
    PAPERCLIP_INVITE_EXPIRY=$(awk -F'Expires: ' '/Expires:/ {print $2; exit}' "$PAPERCLIP_BOOTSTRAP_LOG")
    if [[ -n "$PAPERCLIP_INVITE_URL" ]]; then
      cat << EOF > ~/paperclip.creds

Paperclip Admin Invite
Invite URL: ${PAPERCLIP_INVITE_URL}
Expires: ${PAPERCLIP_INVITE_EXPIRY}
EOF
      msg_ok "Generated Paperclip CEO Invite"
      echo -e "${INFO}${YW} Open this invite URL to finish Paperclip admin setup:${CL}"
      echo -e "${TAB}${GATEWAY}${BGN}${PAPERCLIP_INVITE_URL}${CL}"
      [[ -n "$PAPERCLIP_INVITE_EXPIRY" ]] && echo -e "${TAB}${INFO}${YW}Invite expires: ${PAPERCLIP_INVITE_EXPIRY}${CL}"
    else
      msg_warn "Paperclip authenticated mode is enabled, but no CEO invite was generated automatically"
    fi
  else
    msg_info "Paperclip Bootstrapped in Local Trusted Mode"
  fi
  rm -f "$PAPERCLIP_ONBOARD_LOG" "$PAPERCLIP_BOOTSTRAP_LOG"
  msg_ok "Bootstrapped Paperclip"

  msg_info "Creating Service"
  cat << EOF > /etc/systemd/system/paperclip.service
[Unit]
Description=Paperclip
After=network.target postgresql.service
Requires=postgresql.service

[Service]
Type=simple
User=root
WorkingDirectory=/opt/paperclip-ai
EnvironmentFile=/opt/paperclip-ai/.env
Environment=HOME=/root
Environment=CODEX_HOME=/root/.codex
Environment=PATH=/root/.local/bin:/usr/local/bin:/usr/bin:/bin
Environment=DISABLE_AUTOUPDATER=1
ExecStart=/usr/bin/env pnpm paperclipai run
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
  systemctl enable -q --now paperclip
  msg_ok "Created Service"
}

function post_install_script() {
  msg_ok "Completed Successfully!\n"
  echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
  echo -e "${INFO}${YW}Access it using the following URL:${CL}"
  echo -e "${GATEWAY}${BGN}http://${IP}:3100${CL}"
}

function update_script() {
  header_info
  check_container_storage
  check_container_resources

  if [[ ! -d /opt/paperclip-ai ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi
  [[ -f /opt/paperclip-ai/.env ]] || {
    msg_error "Missing existing Paperclip .env"
    exit 65
  }
  NODE_VERSION="24" NODE_MODULE="corepack" setup_nodejs
  cd /opt/paperclip-ai || exit
  local keep_file
  keep_file=$(mktemp) || exit $?
  node - /opt/paperclip-ai/.env /opt/paperclip-ai > "$keep_file" << 'JS' || {
const fs=require('node:fs'),path=require('node:path'),os=require('node:os');
const env=require('node:util').parseEnv(fs.readFileSync(process.argv[2],'utf8')),root=process.argv[3];
for(const key of ['PAPERCLIP_HOME','PAPERCLIP_CONFIG']) {
 if(!env[key])continue;
 const raw=env[key].startsWith('~/')?path.join(os.homedir(),env[key].slice(2)):env[key];
 const resolved=path.resolve(root,raw);
 if(resolved===root)throw Error(key+' must not be the application source root');
 if(resolved.startsWith(root+'/'))process.stdout.write(path.relative(root,resolved)+'\0');
}
JS
    rm -f -- "$keep_file"
    exit 65
  }
  local -a configured_paths=()
  mapfile -d '' -t configured_paths < "$keep_file"
  rm -f -- "$keep_file"
  local -a CLEAN_INSTALL_KEEP_PATHS=("${CLEAN_INSTALL_KEEP_PATHS[@]}" .env "${configured_paths[@]}")

  if check_for_gh_release "paperclip-ai" "paperclipai/paperclip"; then
    msg_info "Stopping Service"
    systemctl stop paperclip
    msg_ok "Stopped Service"

    CLEAN_INSTALL=1 fetch_and_deploy_gh_release "paperclip-ai" "paperclipai/paperclip" "tarball" "$CHECK_UPDATE_RELEASE"

    msg_info "Rebuilding Paperclip"
    cd /opt/paperclip-ai || exit
    export HUSKY=0
    export NODE_OPTIONS="--max-old-space-size=8192"
    local manager dependency_log dependency_rc
    manager=$(jq -er '.packageManager | select(type=="string" and test("^pnpm@[0-9]+\\.[0-9]+\\.[0-9]+"))' package.json) || exit 65
    $STD corepack prepare "$manager" --activate
    dependency_log=$(mktemp) || exit $?
    if _HOST_LOGFILE="$dependency_log" BUILD_LOG="$dependency_log" $STD pnpm install --frozen-lockfile --reporter=ndjson > "$dependency_log" 2>&1; then dependency_rc=0; else dependency_rc=$?; fi
    $STD cat "$dependency_log"
    if [[ "$dependency_rc" != 0 ]]; then
      if [[ "$dependency_rc" == 1 ]] && jq -Rne '[inputs | select(startswith("{")) | fromjson | select(.level=="error")] as $errors | ($errors|length)>0 and all($errors[]; .name=="pnpm" and .code=="ERR_PNPM_OUTDATED_LOCKFILE" and .err.code=="ERR_PNPM_OUTDATED_LOCKFILE")' "$dependency_log" > /dev/null; then
        rm -f -- "$dependency_log"
        $STD pnpm install --no-frozen-lockfile
      else
        rm -f -- "$dependency_log"
        exit "$dependency_rc"
      fi
    else rm -f -- "$dependency_log"; fi
    $STD pnpm build
    unset NODE_OPTIONS
    msg_ok "Rebuilt Paperclip"

    msg_info "Updating Agent CLIs"
    $STD npm install -g \
      @anthropic-ai/claude-code@latest \
      @openai/codex@latest
    msg_ok "Updated Agent CLIs"

    msg_info "Running Database Migrations"
    $STD node --env-file=/opt/paperclip-ai/.env -e 'const r=require("node:child_process").spawnSync("pnpm",["db:migrate"],{stdio:"inherit"});if(r.error)throw r.error;process.exit(r.status??1)'
    msg_ok "Ran Database Migrations"

    msg_info "Starting Service"
    systemctl start paperclip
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
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "paperclip" -- "$@"
