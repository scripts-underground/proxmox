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
MCP_ROOT_STAGE=""
MCP_CONFIG_STAGE=""
MCP_UNIT_STAGE=""
MCP_PREVIOUS=""
MCP_REMOVING=0
MCP_MARKER="scripts-underground/proxmox-mcp"
MCP_PAYLOAD=(celld/celld app/worker.js app/wrangler.json celld/version)

function header_info() {
  printf '\nproxmox-mcp - read-only scripts-underground LXC catalogue\n\n'
}

function fail() {
  msg_error "$1"
  exit 1
}

function cleanup_installation() {
  local status=$? stage
  trap - EXIT
  trap '' HUP INT TERM
  for stage in "$MCP_STAGE" "$MCP_ROOT_STAGE" "$MCP_CONFIG_STAGE" "$MCP_UNIT_STAGE"; do
    if [[ -n "$stage" ]]; then rm -rf -- "$stage" || status=1; fi
  done
  if ((status)); then
    if ((MCP_REMOVING)); then
      printf '%s\n' 'proxmox-mcp uninstall did not complete. Re-run the script to finish removing it.' >&2
    else
      printf '%s\n' 'proxmox-mcp setup did not complete. Re-run the script to finish or repair it, or run it with PROXMOX_MCP_ACTION=uninstall to remove it.' >&2
      if [[ -n "$MCP_PREVIOUS" ]]; then printf 'Previous payload: %s\n' "$MCP_PREVIOUS" >&2; fi
    fi
  fi
  stop_spinner
  exit "$status"
}

function default_hosts() {
  {
    printf '%s\n' localhost 127.0.0.1 '[::1]'
    hostname
    hostname -f 2> /dev/null || true
    ip -o -4 addr show | awk '{split($4, address, "/"); print address[1]}'
    ip -o -6 addr show scope global | awk '{split($4, address, "/"); print "[" address[1] "]"}'
  } | awk 'NF && !seen[tolower($0)]++ {print tolower($0)}' | paste -sd, -
}

function canonical_bind() {
  # Proxmox ships Perl; its core Socket parser checks literals without DNS.
  LC_ALL=C perl -MSocket=AF_INET,AF_INET6,inet_pton,inet_ntop -e '
    for my $family (AF_INET, AF_INET6) {
      my $bytes = inet_pton($family, $ARGV[0]);
      if (defined $bytes) { print inet_ntop($family, $bytes); exit 0; }
    }
    exit 1;
  ' -- "$1"
}

function validate_listener() {
  local bind=$1 port=$2
  MCP_BIND=$(canonical_bind "$bind") || fail "Invalid MCP bind: use an IPv4 or IPv6 literal."
  [[ "$port" =~ ^[0-9]{1,5}$ ]] && ((10#$port >= 1 && 10#$port <= 65535)) || fail "MCP port must be an integer from 1 to 65535."
}

function validate_artifacts_base() {
  local url=$1 setting=$2
  # The Worker appends /agent/v1/... to this base. A query or fragment
  # would consume that suffix; userinfo is not supported by fetch.
  LC_ALL=C perl -MSocket=AF_INET,AF_INET6,inet_pton -e '
    my ($url) = @ARGV;
    exit 1 if $url =~ /[[:space:][:cntrl:]\x22\x27\\?#]/;
    exit 1 unless $url =~ m{\Ahttps?://(\[[0-9a-fA-F:.]+\]|[a-zA-Z0-9_-]+(?:\.[a-zA-Z0-9_-]+)*\.?)(?::([0-9]+))?(?:/.*)?\z}i;
    my ($host, $port) = ($1, $2);
    exit 1 if defined $port && $port > 65535;
    if ($host =~ /\A\[(.*)\]\z/) { exit !defined inet_pton(AF_INET6, $1); }
    # URL parsers interpret a numeric final label as an IPv4 address.
    if ($host =~ /(?:\A|\.)(?:[0-9]+|0x[0-9a-f]*)\.?\z/i) { exit !defined inet_pton(AF_INET, $host =~ s/\.\z//r); }
  ' -- "$url" || fail "$setting must be an HTTP(S) base URL with a valid host and optional port/path, without credentials, query or fragment."
}

function validate_settings() {
  if [[ ! -e "$MCP_CONFIG/service.env" ]]; then
    validate_listener "$var_mcp_bind" "$var_mcp_port"
    var_mcp_port=$((10#$var_mcp_port))
  fi
  if [[ ! -e "$MCP_CONFIG/.dev.vars" ]]; then
    validate_artifacts_base "$var_mcp_artifacts" var_mcp_artifacts
  fi
}

function curl_download() {
  # Bound connection setup and stalled responses without capping the total download time.
  curl -fsS --connect-timeout 10 --speed-limit 1024 --speed-time 15 "$@"
}

function download_bundle() {
  local base="${REPO_BASE%/}/services/mcp/dist" digest file
  local -A hashes=()
  # Resolve main's pair once per run. The two files must match this completed
  # snapshot even if the mirror advances before either subsequent GET.
  curl_download --location --retry 3 -o "$MCP_STAGE/SHA256SUMS" "$base/SHA256SUMS"
  while read -r digest file; do
    [[ "$digest" =~ ^[a-f0-9]{64}$ && ("$file" == worker.js || "$file" == wrangler.json) ]] || fail "Invalid MCP bundle SHA256SUMS."
    [[ ! ${hashes[$file]+present} ]] || fail "Duplicate MCP bundle checksum: $file."
    hashes[$file]=$digest
  done < "$MCP_STAGE/SHA256SUMS"
  for file in worker.js wrangler.json; do
    [[ ${hashes[$file]+present} ]] || fail "Missing MCP bundle checksum: $file."
    curl_download --location --retry 3 -o "$MCP_STAGE/next/app/$file" "$base/$file"
    test -s "$MCP_STAGE/next/app/$file"
    printf '%s  %s\n' "${hashes[$file]}" "$MCP_STAGE/next/app/$file" | sha256sum -c -
  done
}

function download_payload() {
  msg_info "Downloading celld ${CELLD_VERSION} and the prebuilt MCP bundle"
  MCP_STAGE=$(mktemp -d "$MCP_ROOT/.download.XXXXXX")
  mkdir -p "$MCP_STAGE/next/celld" "$MCP_STAGE/next/app"
  # The PVE bootstrap does not load github.func. Download the exact pinned
  # asset and verify its compressed bytes before extracting or executing it.
  curl_download --location --retry 3 -o "$MCP_STAGE/celld.gz" "https://github.com/denoland/celld/releases/download/v${CELLD_VERSION}/celld-x86_64-unknown-linux-gnu.gz"
  printf '%s  %s\n' "$CELLD_SHA256" "$MCP_STAGE/celld.gz" | sha256sum -c -
  gzip -dc "$MCP_STAGE/celld.gz" > "$MCP_STAGE/next/celld/celld"
  printf '%s\n' "$CELLD_VERSION" > "$MCP_STAGE/next/celld/version"
  download_bundle
  chmod 0755 "$MCP_STAGE/next/celld/celld"
  chmod 0644 "$MCP_STAGE/next/celld/version" "$MCP_STAGE/next/app/worker.js" "$MCP_STAGE/next/app/wrangler.json"
  msg_ok "Verified celld ${CELLD_VERSION} and MCP bundle SHA256"
}

function read_worker_setting() {
  # Read dotenv as data. Match celld 0.6.3's last assignment, optional
  # export, and single/double-quoted values (including continued lines).
  awk -v wanted="$1" -v fallback="${2:-}" '
      function trim(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s); return s }
      { lines[NR] = $0 }
      END {
        for (i = 1; i <= NR; i++) {
          line = trim(lines[i]); sub(/^export /, "", line)
          eq = index(line, "=")
          if (!eq || line ~ /^#/ || trim(substr(line, 1, eq - 1)) == "") continue
          key = trim(substr(line, 1, eq - 1)); value = trim(substr(line, eq + 1))
          q = substr(value, 1, 1)
          if (q == "\047" || q == "\042") {
            if (length(value) > 1 && substr(value, length(value)) == q) value = substr(value, 2, length(value) - 2)
            else for (j = i + 1; j <= NR; j++) {
              close_line = lines[j]; sub(/[[:space:]]+$/, "", close_line)
              if (close_line != "" && substr(close_line, length(close_line)) == q) {
                value = substr(value, 2)
                for (k = i + 1; k < j; k++) value = value "\n" lines[k]
                value = value "\n" substr(close_line, 1, length(close_line) - 1); i = j; break
              }
            }
          }
          if (key == wanted) { saved = value; found = 1 }
        }
        print found ? saved : fallback
      }
    ' "$MCP_CONFIG/.dev.vars"
}

function read_saved_listener() {
  local saved base
  local -a settings
  # Use systemd's EnvironmentFile parser, not shell evaluation or inherited
  # installer defaults. Allow the same quoting as the installed unit.
  saved=$(systemd-run --quiet --wait --pipe --collect --property="EnvironmentFile=$MCP_CONFIG/service.env" /usr/bin/printenv MCP_BIND MCP_PORT) || fail "Cannot read saved MCP bind and port. Check $MCP_CONFIG/service.env."
  mapfile -t settings <<< "$saved"
  [[ ${#settings[@]} == 2 ]] || fail "Cannot read saved MCP bind and port."
  validate_listener "${settings[0]}" "${settings[1]}"
  MCP_PORT=$((10#${settings[1]}))
  case "$MCP_BIND" in
    0.0.0.0) MCP_PROBE_ADDRESS=127.0.0.1 ;;
    ::) MCP_PROBE_ADDRESS='[::1]' ;;
    *:*) MCP_PROBE_ADDRESS="[$MCP_BIND]" ;;
    *) MCP_PROBE_ADDRESS=$MCP_BIND ;;
  esac
  base=$(read_worker_setting ARTIFACTS_BASE_URL 'https://scripts-underground.org')
  validate_artifacts_base "$base" ARTIFACTS_BASE_URL
  MCP_PROBE_HOST=$(select_mcp_host readiness) || fail "Invalid Host for the MCP readiness probe. Check ALLOWED_HOSTS."
}

function select_mcp_host() {
  local mode=$1 family host addresses hosts candidates=$MCP_PROBE_ADDRESS
  if [[ "$mode" == readiness ]]; then
    hosts=$(read_worker_setting ALLOWED_HOSTS) || return
    host=$(awk -v RS=, '{sub(/^[[:space:]]+/, ""); sub(/[[:space:]]+$/, ""); if (length) { print; exit }}' <<< "$hosts")
    host=${host:-$MCP_PROBE_ADDRESS}
    # Readiness can use a proxy alias while connecting to the literal address.
    [[ "$host" != *[[:space:][:cntrl:]]* ]] || return 1
    printf '%s\n' "$host"
    return
  fi
  case "$MCP_BIND" in
    0.0.0.0) family=-4 ;;
    ::) family=-6 ;;
    *) family='' ;;
  esac
  if [[ -n "$family" ]]; then
    addresses=$(ip -o "$family" addr show scope global | awk '{split($4, address, "/"); print address[1]}') || addresses=''
    candidates="${addresses}"$'\n'"${MCP_PROBE_ADDRESS}"$'\nlocalhost'
  fi
  # For every bind, only advertise a direct URL the Worker actually accepts.
  while IFS= read -r host; do
    [[ -n "$host" ]] || continue
    if [[ "$host" == *:* && "$host" != \[*\] ]]; then host="[$host]"; fi
    if probe_mcp_host "$host:$MCP_PORT"; then
      printf '%s\n' "$host"
      return
    fi
  done <<< "$candidates"
  return 1
}

function probe_celld_health() {
  local response
  response=$(curl_download --noproxy '*' --max-time 1 --max-filesize 256 --write-out '\n%{http_code}' \
    "http://$MCP_PROBE_ADDRESS:$MCP_PORT/.well-known/celld/health" 2> /dev/null) &&
    [[ "$response" == '{"ok":true}'$'\n200' ]]
}

function probe_mcp_host() {
  local response
  response=$(curl_download --noproxy '*' --max-time 1 --max-filesize 256 --header "Host: $1" "http://$MCP_PROBE_ADDRESS:$MCP_PORT/" 2> /dev/null) &&
    [[ "$response" == 'proxmox-mcp: read-only LXC catalogue. POST /mcp (Streamable HTTP, JSON).' ]]
}

function wait_for_service() {
  local attempt deadline=$((SECONDS + 30))
  for ((attempt = 0; attempt < 60 && SECONDS < deadline; attempt++)); do
    if systemctl is-active --quiet "$APP" && probe_celld_health && probe_mcp_host "$MCP_PROBE_HOST"; then
      return 0
    fi
    sleep 0.5
  done
  printf 'proxmox-mcp did not become ready at http://%s:%s/; see journalctl -u %s.\n' "$MCP_PROBE_ADDRESS" "$MCP_PORT" "$APP" >&2
  return 1
}

function write_unit() {
  local unit="$1"
  MCP_UNIT_STAGE=$(mktemp -- "${unit%/*}/.proxmox-mcp.XXXXXX")
  cat > "$MCP_UNIT_STAGE" << 'EOF'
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
# Single-node installs have no fleet; page cache or ZFS ARC can trip celld's 76% gate.
Environment=CELLD_READY_FLEET_GATE_MS=0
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
  chmod 0644 "$MCP_UNIT_STAGE"
  mv -fT -- "$MCP_UNIT_STAGE" "$unit"
  MCP_UNIT_STAGE=""
}

function prepare_config() {
  local path
  [[ ! -L "$MCP_CONFIG" ]] || fail "$MCP_CONFIG must not be a symlink."
  [[ ! -e "$MCP_CONFIG" || -d "$MCP_CONFIG" ]] || fail "$MCP_CONFIG is not a directory."
  for path in "$MCP_CONFIG/.dev.vars" "$MCP_CONFIG/service.env"; do
    [[ ! -L "$path" ]] || fail "$path must not be a symlink."
    [[ ! -e "$path" || -f "$path" ]] || fail "$path is not a regular file."
  done
  validate_settings
  install -d -o root -g "$APP" -m 0750 "$MCP_CONFIG"
  # Stage on the same filesystem so a partial write never becomes saved config.
  if [[ ! -e "$MCP_CONFIG/.dev.vars" || ! -e "$MCP_CONFIG/service.env" ]]; then
    MCP_CONFIG_STAGE=$(mktemp -d "$MCP_CONFIG/.stage.XXXXXX")
  fi
  if [[ ! -e "$MCP_CONFIG/.dev.vars" ]]; then
    cat > "$MCP_CONFIG_STAGE/.dev.vars" << EOF
# Worker variables (dotenv, not shell). Restart proxmox-mcp after editing.
ARTIFACTS_BASE_URL=$var_mcp_artifacts
# Hostnames or IPs (IPv6 in brackets), comma separated. Add proxy aliases here.
ALLOWED_HOSTS=$(default_hosts)
# Empty rejects any request carrying Origin. Add exact origins if needed.
ALLOWED_ORIGINS=
EOF
    mv -nT -- "$MCP_CONFIG_STAGE/.dev.vars" "$MCP_CONFIG/.dev.vars"
  fi
  if [[ ! -e "$MCP_CONFIG/service.env" ]]; then
    printf 'MCP_BIND=%s\nMCP_PORT=%s\n' "$var_mcp_bind" "$var_mcp_port" > "$MCP_CONFIG_STAGE/service.env"
    mv -nT -- "$MCP_CONFIG_STAGE/service.env" "$MCP_CONFIG/service.env"
  fi
  chown root:"$APP" "$MCP_CONFIG/.dev.vars" "$MCP_CONFIG/service.env"
  chmod 0640 "$MCP_CONFIG/.dev.vars" "$MCP_CONFIG/service.env"
}

function has_marker() {
  local path="$MCP_ROOT/$1"
  [[ -f "$path" && ! -L "$path" ]] && [[ "$(cat -- "$path")" == "$MCP_MARKER" ]]
}

function ensure_owner() {
  if ! has_marker .owner; then printf '%s\n' "$MCP_MARKER" > "$MCP_ROOT/.owner"; fi
}

function has_legacy_marker() {
  has_marker .managed && ! has_marker .owner
}

function ensure_account() {
  local group=0 user=0
  if getent group "$APP" > /dev/null; then group=1; elif [[ $? != 2 ]]; then fail "Cannot look up group $APP."; fi
  if getent passwd "$APP" > /dev/null; then user=1; elif [[ $? != 2 ]]; then fail "Cannot look up user $APP."; fi
  if ((group || user)) && ! has_marker .account && ! has_legacy_marker; then
    fail "The proxmox-mcp account/group already exists without an .account marker. Refusing to adopt it."
  fi
  if ((!group)); then groupadd --system "$APP"; fi
  if ((!user)); then useradd --system --gid "$APP" --home-dir "$MCP_STATE" --no-create-home --shell /usr/sbin/nologin "$APP"; fi
  if ! has_marker .account; then printf '%s\n' "$MCP_MARKER" > "$MCP_ROOT/.account"; fi
}

function claim_root() {
  # Never adopt an unrelated account, unit or directory and later delete it.
  [[ ! -e "$MCP_ROOT" && ! -L "$MCP_ROOT" ]] || fail "$MCP_ROOT already exists but is not a managed installation."
  [[ ! -e "$MCP_STATE" && ! -L "$MCP_STATE" ]] || fail "$MCP_STATE already exists."
  [[ ! -e "$MCP_UNIT" && ! -L "$MCP_UNIT" ]] || fail "$MCP_UNIT already exists."
  if getent passwd "$APP" > /dev/null || getent group "$APP" > /dev/null; then fail "The proxmox-mcp account/group already exists. Refusing to adopt it."; fi
  MCP_ROOT_STAGE=$(mktemp -d "${MCP_ROOT%/*}/.proxmox-mcp.XXXXXX")
  printf '%s\n' "$MCP_MARKER" > "$MCP_ROOT_STAGE/.owner"
  chmod 0755 "$MCP_ROOT_STAGE"
  mv -nT -- "$MCP_ROOT_STAGE" "$MCP_ROOT"
  [[ ! -d "$MCP_ROOT_STAGE" ]] || fail "$MCP_ROOT already exists but is not a managed installation."
  MCP_ROOT_STAGE=""
}

function converge() {
  local path ready=0
  if has_marker .managed; then ready=1; fi
  if [[ -d "$MCP_ROOT/.previous" ]]; then MCP_PREVIOUS="$MCP_ROOT/.previous"; fi
  ensure_account
  ensure_owner
  prepare_config
  read_saved_listener
  download_payload
  if ((ready)); then
    mkdir "$MCP_STAGE/previous"
    for path in celld app; do
      if [[ -d "$MCP_ROOT/$path" ]]; then cp -a -- "$MCP_ROOT/$path" "$MCP_STAGE/previous/"; fi
    done
    rm -rf -- "$MCP_ROOT/.previous"
    mv -T -- "$MCP_STAGE/previous" "$MCP_ROOT/.previous"
    MCP_PREVIOUS="$MCP_ROOT/.previous"
    mv -T -- "$MCP_ROOT/.managed" "$MCP_STAGE/was-managed"
  fi
  install -d -o "$APP" -g "$APP" -m 0750 "$MCP_STATE" "$MCP_STATE/.celld" "$MCP_STATE/tmp"
  install -d -m 0755 "$MCP_ROOT/celld" "$MCP_ROOT/app"
  for path in "${MCP_PAYLOAD[@]}"; do
    mv -fT -- "$MCP_STAGE/next/$path" "$MCP_ROOT/$path"
  done
  write_unit "$MCP_UNIT"
  if [[ ! -L "$MCP_ROOT/app/.dev.vars" ]]; then ln -sT "$MCP_CONFIG/.dev.vars" "$MCP_ROOT/app/.dev.vars"; fi
  if [[ ! -L "$MCP_ROOT/app/.celld" ]]; then ln -sT "$MCP_STATE/.celld" "$MCP_ROOT/app/.celld"; fi
  systemctl daemon-reload
  # A saved previous generation also identifies a resumed update.
  if [[ -z "$MCP_PREVIOUS" ]]; then systemctl enable "$APP"; fi
  systemctl restart "$APP"
  wait_for_service
  printf '%s\n' "$MCP_MARKER" > "$MCP_STAGE/managed"
  mv -fT -- "$MCP_STAGE/managed" "$MCP_ROOT/.managed"
  msg_ok "Ready: proxmox-mcp (celld ${CELLD_VERSION})"
}

function post_install_script() {
  local host url loopback_notice=''
  if host=$(select_mcp_host client); then
    url="http://${host}:${MCP_PORT}/mcp"
    case "$host" in
      localhost | 127.* | '[::1]' | '[::ffff:127.'*) loopback_notice=$'\nRemote clients need a proxy or tunnel to reach this local URL.' ;;
    esac
    cat << EOF

MCP URL: $url
Read-only public LXC catalogue; no Proxmox API or guest access.
Plain HTTP without authentication: use a trusted network or an HTTPS proxy.$loopback_notice

Claude Code:
  claude mcp add --transport http proxmox-mcp $url

OpenCode V2 (merge into opencode.json):
  {"mcp":{"servers":{"proxmox-mcp":{"type":"remote","url":"$url"}}}}
EOF
  else
    printf '\nNo direct client URL matched the saved ALLOWED_HOSTS. Use the configured endpoint for %s.\n' "$MCP_PROBE_HOST"
  fi
  cat << EOF

Config: $MCP_CONFIG/.dev.vars (Worker), $MCP_CONFIG/service.env (bind/port)
After edits: systemctl restart proxmox-mcp
Logs: journalctl -u proxmox-mcp
Re-run this script to update or uninstall; updates preserve configuration.
EOF
}

function uninstall_script() {
  local remove_config="" unit_state path target
  local -a failures=()
  if [[ -z "${PROXMOX_MCP_ACTION:-}" && -t 0 ]]; then
    read -rp "Also remove the generated config files in $MCP_CONFIG? [y/N]: " remove_config || true
  fi
  MCP_REMOVING=1
  if ! has_marker .uninstalling; then printf '%s\n' "$MCP_MARKER" > "$MCP_ROOT/.uninstalling"; fi
  if has_legacy_marker; then printf '%s\n' "$MCP_MARKER" > "$MCP_ROOT/.account"; fi
  ensure_owner
  rm -f -- "$MCP_ROOT/.managed"
  msg_info "Removing proxmox-mcp service, account, application and state"
  if [[ -e "$MCP_UNIT" || -L "$MCP_UNIT" ]]; then
    if ! systemctl disable --now "$APP"; then
      failures+=("systemctl disable --now")
      systemctl stop "$APP" || failures+=("systemctl stop")
    fi
    rm -f -- "$MCP_UNIT" || failures+=("remove $MCP_UNIT")
  else
    if unit_state=$(systemctl show -p LoadState -p ActiveState --value "$APP.service"); then
      # Only ActiveState can be inactive or failed; a not-found unit may still be running.
      case $'\n'"$unit_state"$'\n' in
        *$'\ninactive\n'* | *$'\nfailed\n'*) ;;
        *) systemctl stop "$APP" || failures+=("systemctl stop") ;;
      esac
    else
      failures+=("systemctl show")
    fi
    for path in "${MCP_UNIT%/*}"/*.wants/"$APP.service"; do
      [[ ! -L "${path%/*}" && -L "$path" ]] || continue
      # Read the literal target, even if dangling or ending in a newline.
      if ! IFS= read -r -d '' target < <(readlink -z -- "$path"); then
        failures+=("readlink $path")
      elif [[ "$target" == "$MCP_UNIT" || "$target" == "../$APP.service" ]]; then
        rm -f -- "$path" || failures+=("remove $path")
      fi
    done
  fi
  systemctl daemon-reload || failures+=("systemctl daemon-reload")
  if unit_state=$(systemctl show -p ActiveState --value "$APP.service"); then
    if [[ "$unit_state" == failed ]]; then
      systemctl reset-failed "$APP.service" || [[ $? == 5 ]] || failures+=("systemctl reset-failed")
    fi
  else
    failures+=("systemctl show ActiveState")
  fi
  if has_marker .account; then
    if getent passwd "$APP" > /dev/null; then
      userdel "$APP" || failures+=("userdel")
    elif [[ $? != 2 ]]; then
      failures+=("getent passwd")
    fi
    if getent group "$APP" > /dev/null; then
      groupdel "$APP" || failures+=("groupdel")
    elif [[ $? != 2 ]]; then
      failures+=("getent group")
    fi
  fi
  if [[ -e "$MCP_STATE" || -L "$MCP_STATE" ]]; then
    rm -rf -- "$MCP_STATE" || failures+=("remove $MCP_STATE")
  fi
  # Kept config remains readable by root only, without an orphaned group ID.
  if [[ -d "$MCP_CONFIG" && ! -L "$MCP_CONFIG" ]]; then
    for path in "$MCP_CONFIG/.dev.vars" "$MCP_CONFIG/service.env"; do
      [[ -e "$path" || -L "$path" ]] || continue
      case "$remove_config" in
        [Yy] | [Yy][Ee][Ss]) rm -f -- "$path" || failures+=("remove $path") ;;
        *) chown -h -- root:root "$path" || failures+=("chown $path") ;;
      esac
    done
    chown -h -- root:root "$MCP_CONFIG" || failures+=("chown $MCP_CONFIG")
    case "$remove_config" in
      [Yy] | [Yy][Ee][Ss]) rmdir --ignore-fail-on-non-empty -- "$MCP_CONFIG" || failures+=("rmdir $MCP_CONFIG") ;;
      *) printf 'Configuration kept in %s.\n' "$MCP_CONFIG" ;;
    esac
  fi
  # Keep proof of ownership until all cleanup succeeds, even after partial removal.
  find "$MCP_ROOT" -mindepth 1 -maxdepth 1 ! -name .owner ! -name .uninstalling ! -name .account -exec rm -rf -- {} + || failures+=("remove payload in $MCP_ROOT")
  if ((${#failures[@]} == 0)); then
    rm -rf -- "$MCP_ROOT" || failures+=("remove $MCP_ROOT")
  fi
  if ((${#failures[@]})); then
    printf 'Uninstall failed: %s\n' "${failures[@]}" >&2
    return 1
  fi
  msg_ok "Uninstalled proxmox-mcp"
}

# framework bootstrap
# shellcheck disable=SC1090
# Dynamic URL resolved at runtime - shellcheck cannot follow
source <(curl_download --location "$REPO_BASE/misc/bootstrap/pve") 2> /dev/null

load_functions
trap cleanup_installation EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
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

# Framework-owned per-app flock is outside the removable payload and stays
# held until this shell and its productive children finish, including EXIT.
app_maintenance_begin "$APP"
# A complete legacy install has only .managed. Never infer ownership from the unit.
if has_marker .uninstalling; then
  ACTION=uninstall
  printf 'Previous uninstall did not finish; completing it.\n'
elif has_marker .managed; then
  printf 'Installed celld version: %s\n' "$(cat "$MCP_ROOT/celld/version" 2> /dev/null || printf unknown)"
  if [[ -z "$ACTION" ]]; then
    read -rp 'Already installed: update / uninstall / abort [abort]: ' ACTION || true
    ACTION="${ACTION:-abort}"
  fi
elif has_marker .owner; then
  if [[ "$ACTION" != uninstall ]]; then printf 'Previous install did not finish; completing it.\n'; fi
else
  [[ -z "$ACTION" ]] || fail "No managed proxmox-mcp installation found."
  claim_root
fi
case "$ACTION" in
  '' | update)
    converge
    post_install_script
    ;;
  uninstall) uninstall_script ;;
  abort) printf 'Aborted.\n' ;;
  *) fail "Choose update, uninstall or abort." ;;
esac
