#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2026 scripts-underground.org
# Author: Alex Indigo (alexindigo)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://github.com/scripts-underground/proxmox

set -euo pipefail

APP="proxmox-mcp"
var_mcp_bind="${var_mcp_bind:-0.0.0.0}"
var_mcp_port="${var_mcp_port:-9876}"
var_mcp_artifacts="${var_mcp_artifacts:-https://scripts-underground.org}"
CELLD_VERSION="0.6.3"
# SHA256 of the compressed upstream release asset, not the extracted executable.
CELLD_SHA256="5084a083472cf036551a7eac63fa24d22bb9a56323c517f63205724c12783047"
MCP_ROOT="/opt/proxmox-mcp"
MCP_STATE="/var/lib/proxmox-mcp"
MCP_CONFIG="/etc/proxmox-mcp"
MCP_UNIT="/etc/systemd/system/proxmox-mcp.service"
MCP_STAGE=""

function header_info() {
  printf '\nproxmox-mcp - read-only scripts-underground LXC catalogue\n\n'
}

function fail() {
  msg_error "$1"
  exit 1
}

function cleanup_download() {
  if [[ -n "$MCP_STAGE" ]]; then rm -rf -- "$MCP_STAGE"; fi
  stop_spinner
}

function default_hosts() {
  {
    printf '%s\n' localhost 127.0.0.1
    hostname
    hostname -f 2> /dev/null || true
    ip -o -4 addr show | awk '{split($4, address, "/"); print address[1]}'
  } | awk 'NF && !seen[tolower($0)]++ {print tolower($0)}' | paste -sd, -
}

function validate_settings() {
  [[ "$var_mcp_bind" =~ ^[a-zA-Z0-9.:_-]+$ && "$var_mcp_bind" != -* ]] || fail "Invalid var_mcp_bind: use an IP address or hostname."
  [[ "$var_mcp_port" =~ ^[0-9]{1,5}$ ]] || fail "var_mcp_port must be an integer from 1 to 65535."
  ((10#$var_mcp_port >= 1 && 10#$var_mcp_port <= 65535)) || fail "var_mcp_port must be from 1 to 65535."
  var_mcp_port=$((10#$var_mcp_port))
  [[ "$var_mcp_artifacts" =~ ^https?://[^[:space:]\"\'\\]+$ ]] || fail "var_mcp_artifacts must be a single HTTP(S) URL without quotes or whitespace."
}

function download_payload() {
  msg_info "Downloading celld ${CELLD_VERSION} and the prebuilt MCP bundle"
  MCP_STAGE=$(mktemp -d "$MCP_ROOT/.download.XXXXXX")
  # The PVE bootstrap does not load github.func. Download the exact pinned
  # asset and verify its compressed bytes before extracting or executing it.
  curl -fsSL --retry 3 -o "$MCP_STAGE/celld.gz" "https://github.com/denoland/celld/releases/download/v${CELLD_VERSION}/celld-x86_64-unknown-linux-gnu.gz"
  printf '%s  %s\n' "$CELLD_SHA256" "$MCP_STAGE/celld.gz" | sha256sum -c -
  gzip -dc "$MCP_STAGE/celld.gz" > "$MCP_STAGE/celld"
  chmod 0755 "$MCP_STAGE/celld"
  curl -fsSL --retry 3 -o "$MCP_STAGE/worker.js" "$REPO_BASE/services/mcp/dist/worker.js"
  curl -fsSL --retry 3 -o "$MCP_STAGE/wrangler.json" "$REPO_BASE/services/mcp/dist/wrangler.json"
  test -s "$MCP_STAGE/worker.js"
  test -s "$MCP_STAGE/wrangler.json"
  msg_ok "Verified celld ${CELLD_VERSION} SHA256; downloaded prebuilt bundle"
}

function publish_payload() {
  install -m 0755 "$MCP_STAGE/celld" "$MCP_ROOT/celld/celld.new"
  install -m 0644 "$MCP_STAGE/worker.js" "$MCP_ROOT/app/worker.js.new"
  install -m 0644 "$MCP_STAGE/wrangler.json" "$MCP_ROOT/app/wrangler.json.new"
  mv -f "$MCP_ROOT/celld/celld.new" "$MCP_ROOT/celld/celld"
  mv -f "$MCP_ROOT/app/worker.js.new" "$MCP_ROOT/app/worker.js"
  mv -f "$MCP_ROOT/app/wrangler.json.new" "$MCP_ROOT/app/wrangler.json"
  printf '%s\n' "$CELLD_VERSION" > "$MCP_ROOT/celld/version"
  rm -rf -- "$MCP_STAGE"
  MCP_STAGE=""
}

function write_unit() {
  cat > "$MCP_UNIT" << 'EOF'
[Unit]
Description=Read-only scripts-underground MCP catalogue
Wants=network-online.target
After=network-online.target

[Service]
Type=simple
User=proxmox-mcp
Group=proxmox-mcp
WorkingDirectory=/opt/proxmox-mcp/app
Environment=HOME=/var/lib/proxmox-mcp
Environment=TMPDIR=/var/lib/proxmox-mcp/tmp
EnvironmentFile=/etc/proxmox-mcp/service.env
ExecStart=/opt/proxmox-mcp/celld/celld dev . --no-watch --host ${MCP_BIND} --port ${MCP_PORT}
Restart=on-failure
RestartSec=5
UMask=0077
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
PrivateDevices=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
RestrictSUIDSGID=true
CapabilityBoundingSet=
ReadWritePaths=/var/lib/proxmox-mcp

[Install]
WantedBy=multi-user.target
EOF
  chmod 0644 "$MCP_UNIT"
  systemctl daemon-reload
}

function install_script() {
  validate_settings
  # Never adopt an unrelated account, unit or directory and later delete it.
  [[ ! -e "$MCP_ROOT" && ! -L "$MCP_ROOT" ]] || fail "$MCP_ROOT already exists but is not a managed installation."
  [[ ! -e "$MCP_STATE" && ! -L "$MCP_STATE" ]] || fail "$MCP_STATE already exists."
  [[ ! -e "$MCP_UNIT" && ! -L "$MCP_UNIT" ]] || fail "$MCP_UNIT already exists."
  if getent passwd "$APP" > /dev/null || getent group "$APP" > /dev/null; then fail "The proxmox-mcp account/group already exists. Refusing to adopt it."; fi
  [[ ! -L "$MCP_CONFIG" ]] || fail "$MCP_CONFIG must not be a symlink."
  install -d -m 0755 "$MCP_ROOT" "$MCP_ROOT/celld" "$MCP_ROOT/app"
  printf '%s\n' 'scripts-underground/proxmox-mcp' > "$MCP_ROOT/.managed"
  download_payload
  msg_info "Creating dedicated user, configuration and hardened service"
  useradd --system --user-group --home-dir "$MCP_STATE" --no-create-home --shell /usr/sbin/nologin "$APP"
  install -d -o "$APP" -g "$APP" -m 0750 "$MCP_STATE" "$MCP_STATE/.celld" "$MCP_STATE/tmp"
  install -d -o root -g "$APP" -m 0750 "$MCP_CONFIG"
  if [[ ! -e "$MCP_CONFIG/.dev.vars" ]]; then
    cat > "$MCP_CONFIG/.dev.vars" << EOF
# Worker variables (dotenv, not shell). Restart proxmox-mcp after editing.
ARTIFACTS_BASE_URL=$var_mcp_artifacts
# Bare hostnames/IPs, comma separated; ports are ignored. Add proxy aliases here.
ALLOWED_HOSTS=$(default_hosts)
# Empty rejects any request carrying Origin. Add exact origins if needed.
ALLOWED_ORIGINS=
EOF
  fi
  if [[ ! -e "$MCP_CONFIG/service.env" ]]; then
    printf 'MCP_BIND=%s\nMCP_PORT=%s\n' "$var_mcp_bind" "$var_mcp_port" > "$MCP_CONFIG/service.env"
  fi
  chown root:"$APP" "$MCP_CONFIG/.dev.vars" "$MCP_CONFIG/service.env"
  chmod 0640 "$MCP_CONFIG/.dev.vars" "$MCP_CONFIG/service.env"
  ln -s "$MCP_CONFIG/.dev.vars" "$MCP_ROOT/app/.dev.vars"
  ln -s "$MCP_STATE/.celld" "$MCP_ROOT/app/.celld"
  publish_payload
  write_unit
  systemctl enable --now "$APP"
  msg_ok "Installed proxmox-mcp (celld ${CELLD_VERSION})"
}

function post_install_script() {
  local host_ip port url
  host_ip=$(ip -o -4 addr show scope global | awk 'NR==1 {split($4, address, "/"); print address[1]}')
  port=$(sed -n 's/^MCP_PORT=//p' "$MCP_CONFIG/service.env")
  url="http://${host_ip:-127.0.0.1}:${port}/mcp"
  cat << EOF

MCP URL: $url
Read-only public LXC catalogue; no Proxmox API or guest access.
Plain HTTP without authentication: use a trusted network or an HTTPS proxy.

Claude Code:
  claude mcp add --transport http proxmox-mcp $url

OpenCode V2 (merge into opencode.json):
  {"mcp":{"servers":{"proxmox-mcp":{"type":"remote","url":"$url"}}}}

Config: $MCP_CONFIG/.dev.vars (Worker), $MCP_CONFIG/service.env (bind/port)
After edits: systemctl restart proxmox-mcp
Logs: journalctl -u proxmox-mcp
Re-run this script to update or uninstall; updates preserve configuration.
EOF
}

function update_script() {
  download_payload
  msg_info "Updating binary and bundle; preserving /etc/proxmox-mcp"
  systemctl stop "$APP"
  publish_payload
  write_unit
  systemctl restart "$APP"
  msg_ok "Updated proxmox-mcp (celld ${CELLD_VERSION}); configuration kept"
}

function uninstall_script() {
  local remove_config=""
  if [[ -z "${PROXMOX_MCP_ACTION:-}" && -t 0 ]]; then
    read -rp "Also remove the generated config files in $MCP_CONFIG? [y/N]: " remove_config || true
  fi
  msg_info "Removing proxmox-mcp service, account, application and state"
  systemctl disable --now "$APP"
  rm -f "$MCP_UNIT"
  systemctl daemon-reload
  systemctl reset-failed "$APP" 2> /dev/null || true
  if getent passwd "$APP" > /dev/null; then userdel "$APP"; fi
  if getent group "$APP" > /dev/null; then groupdel "$APP"; fi
  rm -rf -- "$MCP_ROOT" "$MCP_STATE"
  # Kept config remains readable by root only, without an orphaned group ID.
  if [[ -d "$MCP_CONFIG" ]]; then
    chown root:root "$MCP_CONFIG" "$MCP_CONFIG/.dev.vars" "$MCP_CONFIG/service.env"
  fi
  case "$remove_config" in
    [Yy] | [Yy][Ee][Ss])
      rm -f "$MCP_CONFIG/.dev.vars" "$MCP_CONFIG/service.env"
      rmdir "$MCP_CONFIG" 2> /dev/null || true
      ;;
    *) printf 'Configuration kept in %s.\n' "$MCP_CONFIG" ;;
  esac
  msg_ok "Uninstalled proxmox-mcp"
}

# framework bootstrap
# shellcheck disable=SC1090
# Dynamic URL resolved at runtime - shellcheck cannot follow
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/pve") 2> /dev/null

load_functions
trap cleanup_download EXIT
header_info
[[ "$EUID" -eq 0 ]] || fail "Run this script as root on a Proxmox host."
[[ "$(dpkg --print-architecture)" == amd64 ]] || fail "proxmox-mcp supports amd64 only (pinned celld x86_64 Linux build)."

ACTION="${PROXMOX_MCP_ACTION:-}"
case "$ACTION" in
  '' | update | uninstall) ;;
  abort)
    printf 'Aborted.\n'
    exit 0
    ;;
  *) fail "PROXMOX_MCP_ACTION must be update, uninstall or abort." ;;
esac

if [[ -f "$MCP_ROOT/.managed" ]] && [[ "$(cat "$MCP_ROOT/.managed")" == scripts-underground/proxmox-mcp ]]; then
  printf 'Installed celld version: %s\n' "$(cat "$MCP_ROOT/celld/version" 2> /dev/null || printf unknown)"
  if [[ -z "$ACTION" ]]; then
    read -rp 'Already installed: update / uninstall / abort [abort]: ' ACTION || true
    ACTION="${ACTION:-abort}"
  fi
  case "$ACTION" in
    update)
      update_script
      post_install_script
      ;;
    uninstall) uninstall_script ;;
    abort) printf 'Aborted.\n' ;;
    *) fail "Choose update, uninstall or abort." ;;
  esac
else
  [[ -z "$ACTION" ]] || fail "No managed proxmox-mcp installation found."
  install_script
  post_install_script
fi
