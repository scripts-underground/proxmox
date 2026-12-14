#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2026 scripts-underground.org
# Author: Alex Indigo (alexindigo)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://github.com/scripts-underground/proxmox

APP="Proxmox Scripts MCP"
var_hostname="${var_hostname:-proxmox-mcp}"
var_tags="${var_tags:-proxmox;ai}"
var_cpu="${var_cpu:-1}"
var_ram="${var_ram:-512}"
var_disk="${var_disk:-4}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_unprivileged="${var_unprivileged:-1}"
var_lxc_port="${var_lxc_port:-80}"
var_lxc_artifacts="${var_lxc_artifacts:-https://scripts-underground.org}"
var_lxc_celld_version="${var_lxc_celld_version:-0.6.3}"
var_lxc_celld_sha256="${var_lxc_celld_sha256:-5084a083472cf036551a7eac63fa24d22bb9a56323c517f63205724c12783047}"

function install_script() {
  local root=/opt/proxmox-mcp state=/var/lib/proxmox-mcp config=/etc/proxmox-mcp
  local bundle="${REPO_BASE%/}/services/mcp/dist"
  local url_pattern='^https?://(\[[0-9a-fA-F:.]+\]|[a-zA-Z0-9_-]+(\.[a-zA-Z0-9_-]+)*\.?)(:([0-9]{1,5}))?(/.*)?$'
  local probe_addr=127.0.0.1 probe_host=127.0.0.1
  local port hosts stage file deadline response

  if [[ "$(get_system_arch)" != amd64 ]]; then
    msg_error "Proxmox Scripts MCP requires amd64."
    return 1
  fi
  if ! [[ "$var_lxc_port" =~ ^[0-9]{1,5}$ ]] || ! ((10#$var_lxc_port >= 1 && 10#$var_lxc_port <= 65535)); then
    msg_error "var_lxc_port must be an integer from 1 to 65535."
    return 1
  fi
  port=$((10#$var_lxc_port))
  if [[ "$var_lxc_artifacts" == *[[:space:][:cntrl:]\?\#\"\'\\]* ]] || ! [[ "$var_lxc_artifacts" =~ $url_pattern ]] ||
    ((10#${BASH_REMATCH[4]:-0} > 65535)); then
    msg_error "var_lxc_artifacts must be an HTTP(S) base URL without credentials, spaces, a query or a fragment."
    return 1
  fi
  if ! [[ "$var_lxc_celld_version" =~ ^[a-zA-Z0-9._-]+$ && "$var_lxc_celld_sha256" =~ ^[[:xdigit:]]{64}$ ]]; then
    msg_error "A celld release version and 64-digit SHA256 are required."
    return 1
  fi

  msg_info "Installing dependencies"
  $STD apt install -y curl gzip ca-certificates
  msg_ok "Installed dependencies"

  if ! getent passwd proxmox-mcp > /dev/null; then
    useradd --system --user-group --home-dir "$state" --no-create-home --shell /usr/sbin/nologin proxmox-mcp
  fi
  install -d -o root -g root -m 0755 "$root" "$root/celld" "$root/app"
  install -d -o proxmox-mcp -g proxmox-mcp -m 0750 "$state" "$state/.celld" "$state/tmp"
  install -d -o root -g proxmox-mcp -m 0750 "$config"

  msg_info "Downloading and verifying celld and the MCP bundle"
  (
    stage=$(mktemp -d "$root/.install.XXXXXX")
    trap 'rm -rf -- "$stage"' EXIT
    cd "$stage" || exit
    curl -fsSL --retry 3 --connect-timeout 10 --speed-limit 1024 --speed-time 15 -o celld.gz \
      "https://github.com/denoland/celld/releases/download/v${var_lxc_celld_version}/celld-x86_64-unknown-linux-gnu.gz"
    printf '%s  celld.gz\n' "$var_lxc_celld_sha256" | sha256sum -c --strict -
    gzip -dc celld.gz > celld
    printf '%s\n' "$var_lxc_celld_version" > version

    curl -fsSL --retry 3 --connect-timeout 10 --speed-limit 1024 --speed-time 15 -o SHA256SUMS "$bundle/SHA256SUMS"
    if ! LC_ALL=C awk '
      NF != 2 || length($1) != 64 || $1 ~ /[^[:xdigit:]]/ ||
        ($2 != "worker.js" && $2 != "wrangler.json") || seen[$2]++ { exit 1 }
      { printf "%s  %s\n", $1, $2 }
      END { if (!seen["worker.js"] || !seen["wrangler.json"]) exit 1 }
    ' SHA256SUMS > checksums; then
      msg_error "Invalid MCP bundle SHA256SUMS: expected one checksum each for worker.js and wrangler.json."
      exit 1
    fi
    for file in worker.js wrangler.json; do
      curl -fsSL --retry 3 --connect-timeout 10 --speed-limit 1024 --speed-time 15 -o "$file" "$bundle/$file"
      test -s "$file"
    done
    sha256sum -c --strict checksums

    chmod 0755 celld
    chmod 0644 version worker.js wrangler.json
    mv -fT -- celld "$root/celld/celld"
    mv -fT -- worker.js "$root/app/worker.js"
    mv -fT -- wrangler.json "$root/app/wrangler.json"
    mv -fT -- version "$root/celld/version"
  )
  msg_ok "Installed verified celld and MCP bundle"

  if [[ ! -e "$config/service.env" ]]; then
    printf 'MCP_BIND=0.0.0.0\nMCP_PORT=%s\n' "$port" |
      install -o root -g proxmox-mcp -m 0640 /dev/stdin "$config/service.env"
  fi
  if [[ ! -e "$config/.dev.vars" ]]; then
    hosts=$(
      {
        printf '%s\n' localhost 127.0.0.1 '[::1]'
        hostname
        hostname -f 2> /dev/null || true
        ip -o -4 addr show | awk '{split($4, address, "/"); print address[1]}'
        ip -o -6 addr show scope global | awk '{split($4, address, "/"); print "[" address[1] "]"}'
      } | awk 'NF && !seen[tolower($0)]++ {print tolower($0)}' | paste -sd, -
    )
    printf 'ARTIFACTS_BASE_URL=%s\nALLOWED_ORIGINS=\nALLOWED_HOSTS=%s\n' "$var_lxc_artifacts" "$hosts" |
      install -o root -g proxmox-mcp -m 0640 /dev/stdin "$config/.dev.vars"
  fi
  ln -sfnT "$config/.dev.vars" "$root/app/.dev.vars"
  ln -sfnT "$state/.celld" "$root/app/.celld"

  msg_info "Starting Proxmox Scripts MCP"
  cat > /etc/systemd/system/proxmox-mcp.service << 'EOF'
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
# Single-node LXC has no fleet; page cache otherwise trips celld's 76% headroom gate.
Environment=CELLD_READY_FLEET_GATE_MS=0
Environment=MCP_BIND=0.0.0.0
Environment=MCP_PORT=80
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
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
ReadWritePaths=/var/lib/proxmox-mcp

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable -q --now proxmox-mcp
  deadline=$((SECONDS + 30))
  while ((SECONDS < deadline)); do
    if systemctl is-active --quiet proxmox-mcp &&
      response=$(curl -fsS --noproxy '*' --max-time 1 "http://${probe_addr}:${port}/.well-known/celld/health" 2> /dev/null) &&
      [[ "$response" == '{"ok":true}' ]] &&
      response=$(curl -fsS --noproxy '*' --max-time 1 --header "Host: ${probe_host}" "http://${probe_addr}:${port}/" 2> /dev/null) &&
      [[ "$response" == 'proxmox-mcp: read-only LXC catalogue. POST /mcp (Streamable HTTP, JSON).' ]]; then
      msg_ok "Proxmox Scripts MCP is ready"
      return 0
    fi
    sleep 0.25
  done
  msg_error "Proxmox Scripts MCP did not become ready on port $port. See journalctl -u proxmox-mcp."
  return 1
}

function post_install_script() {
  local host="$IP" port=$((10#$var_lxc_port)) port_suffix=
  if [[ "$host" == *:* ]]; then host="[$host]"; fi
  if ((port != 80)); then port_suffix=":$port"; fi
  msg_ok "Completed successfully!\n"
  echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
  echo -e "${INFO}${YW}Access it using the following URL:${CL}"
  echo -e "${GATEWAY}${BGN}http://${host}${port_suffix}/mcp${CL}"
  echo "For a reverse proxy, add its hostname to ALLOWED_HOSTS in /etc/proxmox-mcp/.dev.vars."
}

function update_script() {
  header_info
  check_container_storage
  check_container_resources

  local root=/opt/proxmox-mcp bundle="${REPO_BASE%/}/services/mcp/dist"
  local installed_version='' saved bind port probe_addr probe_host='' stage file deadline response update_status
  local -a listener
  if [[ ! -x "$root/celld/celld" ]]; then
    msg_error "Cannot find the installed celld binary at $root/celld/celld."
    return 1
  fi
  if [[ "$(get_system_arch)" != amd64 ]]; then
    msg_error "Proxmox Scripts MCP requires amd64."
    return 1
  fi

  # Have systemd parse EnvironmentFile without expanding shell arguments.
  if ! saved=$(systemd-run --quiet --wait --pipe --collect \
    --property=Environment=MCP_BIND=0.0.0.0 \
    --property=Environment=MCP_PORT=80 \
    --property=EnvironmentFile=/etc/proxmox-mcp/service.env \
    /usr/bin/printenv MCP_BIND MCP_PORT); then
    msg_error "Cannot read the saved MCP listener from /etc/proxmox-mcp/service.env."
    return 1
  fi
  mapfile -t listener <<< "$saved"
  bind=${listener[0]}
  port=${listener[1]:-}
  if ((${#listener[@]} != 2)) || ! [[ "$port" =~ ^[0-9]{1,5}$ ]] || ! ((10#$port >= 1 && 10#$port <= 65535)); then
    msg_error "MCP_PORT in /etc/proxmox-mcp/service.env must be an integer from 1 to 65535."
    return 1
  fi
  port=$((10#$port))
  case "$bind" in
    0.0.0.0) probe_addr=127.0.0.1 ;;
    ::) probe_addr='[::1]' ;;
    *:*) probe_addr="[$bind]" ;;
    *) probe_addr=$bind ;;
  esac
  if [[ -f /etc/proxmox-mcp/.dev.vars ]]; then
    # Match celld's dotenv quoting and last assignment without sourcing the file.
    probe_host=$(awk '
      function trim(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s); return s }
      { lines[NR] = $0 }
      END {
        for (i = 1; i <= NR; i++) {
          line = trim(lines[i]); sub(/^export /, "", line)
          eq = index(line, "=")
          if (!eq || line ~ /^#/) continue
          key = trim(substr(line, 1, eq - 1)); value = trim(substr(line, eq + 1))
          quote = substr(value, 1, 1)
          if (quote == "\047" || quote == "\042") {
            if (length(value) > 1 && substr(value, length(value)) == quote) {
              value = substr(value, 2, length(value) - 2)
            } else for (j = i + 1; j <= NR; j++) {
              closing = lines[j]; sub(/[[:space:]]+$/, "", closing)
              if (closing != "" && substr(closing, length(closing)) == quote) {
                value = substr(value, 2)
                for (k = i + 1; k < j; k++) value = value "\n" lines[k]
                value = value "\n" substr(closing, 1, length(closing) - 1)
                i = j; break
              }
            }
          }
          if (key == "ALLOWED_HOSTS") hosts = value
        }
        count = split(hosts, candidates, ",")
        for (i = 1; i <= count; i++) {
          host = trim(candidates[i])
          if (host != "") { print host; exit }
        }
      }
    ' /etc/proxmox-mcp/.dev.vars) || return $?
  fi
  probe_host=${probe_host:-$probe_addr}
  if [[ "$probe_host" == *[[:space:][:cntrl:]]* ]]; then
    msg_error "Invalid Host for the MCP readiness probe. Check ALLOWED_HOSTS in /etc/proxmox-mcp/.dev.vars."
    return 1
  fi
  if [[ -f "$root/celld/version" ]]; then
    installed_version=$(cat "$root/celld/version")
  fi

  msg_info "Downloading and verifying the MCP update"
  (
    stage=$(mktemp -d "$root/.update.XXXXXX")
    trap 'rm -rf -- "$stage"' EXIT
    cd "$stage" || exit
    if [[ "$installed_version" != "$var_lxc_celld_version" ]]; then
      if ! [[ "$var_lxc_celld_version" =~ ^[a-zA-Z0-9._-]+$ && "$var_lxc_celld_sha256" =~ ^[[:xdigit:]]{64}$ ]]; then
        msg_error "A celld release version and 64-digit SHA256 are required."
        exit 1
      fi
      curl -fsSL --retry 3 --connect-timeout 10 --speed-limit 1024 --speed-time 15 -o celld.gz \
        "https://github.com/denoland/celld/releases/download/v${var_lxc_celld_version}/celld-x86_64-unknown-linux-gnu.gz"
      printf '%s  celld.gz\n' "$var_lxc_celld_sha256" | sha256sum -c --strict -
      gzip -dc celld.gz > celld
      chmod 0755 celld
      printf '%s\n' "$var_lxc_celld_version" > version
      chmod 0644 version
    fi

    curl -fsSL --retry 3 --connect-timeout 10 --speed-limit 1024 --speed-time 15 -o SHA256SUMS "$bundle/SHA256SUMS"
    if ! LC_ALL=C awk '
      NF != 2 || length($1) != 64 || $1 ~ /[^[:xdigit:]]/ ||
        ($2 != "worker.js" && $2 != "wrangler.json") || seen[$2]++ { exit 1 }
      { printf "%s  %s\n", $1, $2 }
      END { if (!seen["worker.js"] || !seen["wrangler.json"]) exit 1 }
    ' SHA256SUMS > checksums; then
      msg_error "Invalid MCP bundle SHA256SUMS: expected one checksum each for worker.js and wrangler.json."
      exit 1
    fi
    for file in worker.js wrangler.json; do
      curl -fsSL --retry 3 --connect-timeout 10 --speed-limit 1024 --speed-time 15 -o "$file" "$bundle/$file"
      test -s "$file"
    done
    sha256sum -c --strict checksums
    chmod 0644 worker.js wrangler.json

    # Keep the last healthy payload for manual recovery, including across failed retries.
    if systemctl is-active --quiet proxmox-mcp &&
      response=$(curl -fsS --noproxy '*' --max-time 1 "http://${probe_addr}:${port}/.well-known/celld/health" 2> /dev/null) &&
      [[ "$response" == '{"ok":true}' ]]; then
      mkdir -p -- "$stage/previous/celld" "$stage/previous/app" || exit 1
      cp -p -- "$root/celld/celld" "$stage/previous/celld/" || exit 1
      if [[ -f "$root/celld/version" ]]; then
        cp -p -- "$root/celld/version" "$stage/previous/celld/" || exit 1
      fi
      cp -p -- "$root/app/worker.js" "$root/app/wrangler.json" "$stage/previous/app/" || exit 1
      rm -rf -- "$root/.previous" && mv -fT -- "$stage/previous" "$root/.previous" || exit 1
    fi

    if [[ -f celld ]]; then
      mv -fT -- celld "$root/celld/celld"
    fi
    mv -fT -- worker.js "$root/app/worker.js"
    mv -fT -- wrangler.json "$root/app/wrangler.json"

    systemctl restart proxmox-mcp
    deadline=$((SECONDS + 30))
    while ((SECONDS < deadline)); do
      if systemctl is-active --quiet proxmox-mcp &&
        response=$(curl -fsS --noproxy '*' --max-time 1 "http://${probe_addr}:${port}/.well-known/celld/health" 2> /dev/null) &&
        [[ "$response" == '{"ok":true}' ]] &&
        response=$(curl -fsS --noproxy '*' --max-time 1 --header "Host: ${probe_host}" "http://${probe_addr}:${port}/" 2> /dev/null) &&
        [[ "$response" == 'proxmox-mcp: read-only LXC catalogue. POST /mcp (Streamable HTTP, JSON).' ]]; then
        if [[ -f version ]]; then
          mv -fT -- version "$root/celld/version"
        fi
        msg_ok "Updated Proxmox Scripts MCP"
        exit 0
      fi
      sleep 0.25
    done
    msg_error "Proxmox Scripts MCP did not become ready on port $port. See journalctl -u proxmox-mcp."
    if [[ -d "$root/.previous" ]]; then
      printf 'Previous payload: %s\n' "$root/.previous" >&2
    fi
    exit 1
  )
  update_status=$?
  ((update_status == 0)) || return "$update_status"
  exit 0
}

# shellcheck disable=SC1090
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "proxmox-mcp" -- "$@"
