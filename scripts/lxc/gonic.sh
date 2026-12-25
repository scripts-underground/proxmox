#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2026 scripts-underground.org
# Author: Alex Indigo (alexindigo)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://github.com/sentriz/gonic

# shellcheck disable=SC2034
APP="Gonic"
var_tags="${var_tags:-music;streaming}"
var_cpu="${var_cpu:-1}"
var_ram="${var_ram:-512}"
var_disk="${var_disk:-4}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"
var_lxc_git_repo="${var_lxc_git_repo:-sentriz/gonic}"

function install_script() {
  msg_info "Installing Dependencies"
  $STD apt install -y ffmpeg
  msg_ok "Installed Dependencies"

  local SYS_ARCH
  SYS_ARCH=$(get_system_arch) || return $?
  [[ "$SYS_ARCH" == amd64 || "$SYS_ARCH" == arm64 ]] || return 65
  fetch_and_deploy_gh_release "gonic" "$var_lxc_git_repo" "singlefile" "latest" "/opt/gonic" "gonic-linux-${SYS_ARCH}-*" || return $?
  mkdir -p /opt/gonic/{music,cache,podcasts,playlists}

  msg_info "Creating Service"
  cat << EOF > /etc/systemd/system/gonic.service
[Unit]
Description=Gonic Music Streamer
After=network.target

[Service]
Type=simple
User=root
ExecStart=/opt/gonic/gonic -music-path /opt/gonic/music -cache-path /opt/gonic/cache -podcast-path /opt/gonic/podcasts -playlists-path /opt/gonic/playlists -listen-addr :80 -scan-at-start-enabled
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
  systemctl enable -q --now gonic
  msg_ok "Created Service"
}

function post_install_script() {
  msg_ok "Completed successfully!\n"
  echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
  echo -e "${INFO}${YW}Access it using the following URL:${CL}"
  echo -e "${GATEWAY}${BGN}http://${IP}${CL}"
  echo -e "${INFO}${YW}Place your music files in /opt/gonic/music/ or mount your music library there.${CL}"
  echo -e "${INFO}${YW}Gonic scans the music directory on startup and serves via Subsonic API.${CL}"
}

function update_script() {
  # Hook-local definitions survive the frozen bundle boundary. Only these exact
  # generated commands are rewritten; systemd supplies configured argv as data.
  gonic_service_compatibility() {
    local -
    set +x
    local unit=/etc/systemd/system/gonic.service bus property fragment dropins load active commands
    local old='/opt/gonic/gonic -music-path /opt/gonic/music -cache-path /opt/gonic/cache -podcast-path /opt/gonic/podcasts -playlist-path /opt/gonic/playlists -listen-addr :80'
    local intermediate='/opt/gonic/gonic -music-path /opt/gonic/music -cache-path /opt/gonic/cache -podcast-path /opt/gonic/podcasts -playlists-path /opt/gonic/playlists -listen-addr :80'
    local corrected="$intermediate -scan-at-start-enabled" selected='' stage='' identity status=0 cleanup=0 count corrected_count

    gonic_service_property() {
      local value result=0
      value=$(busctl --system --json=short get-property org.freedesktop.systemd1 "$bus" "org.freedesktop.systemd1.$1" "$2" 2> /dev/null) || result=$?
      if [[ "$result" != 0 ]]; then
        msg_error "Cannot read gonic.service $2 (status=$result)" >&2
        return "$result"
      fi
      # Validate one complete native property, including every command tuple.
      jq -cse --arg signature "$3" '
        def string: type == "string" and (contains("\u0000") | not);
        def uint: type == "number" and . >= 0 and floor == .;
        def int: type == "number" and floor == .;
        select(length == 1) | .[0] |
        select(type == "object" and .type == $signature) | .data |
        select(if $signature == "s" then string
          elif $signature == "as" then type == "array" and all(.[]; string)
          else type == "array" and all(.[]; type == "array" and length == 10 and
            (.[0] | string and startswith("/")) and
            (.[1] | type == "array" and length > 0 and all(.[]; string)) and
            (.[2] | type == "boolean") and all(.[3:8][]; uint) and all(.[8:10][]; int)) end)
      ' <<< "$value" 2> /dev/null || {
        msg_error "Invalid gonic.service $2 property" >&2
        return 65
      }
    }
    gonic_service_read() {
      property=$(busctl --system --json=short call org.freedesktop.systemd1 /org/freedesktop/systemd1 org.freedesktop.systemd1.Manager GetUnit s gonic.service 2> /dev/null) || {
        status=$?
        msg_error "Cannot resolve gonic.service (status=$status)" >&2
        return "$status"
      }
      bus=$(jq -ers 'select(length == 1) | .[0] | select(.type == "o") | .data |
        select(type == "array" and length == 1) | .[0] |
        select(type == "string" and test("^/([A-Za-z0-9_]+/)*[A-Za-z0-9_]+$"))' <<< "$property" 2> /dev/null) || {
        msg_error 'Invalid systemd GetUnit response for gonic.service' >&2
        return 65
      }
      fragment=$(gonic_service_property Unit FragmentPath s) || return $?
      dropins=$(gonic_service_property Unit DropInPaths as) || return $?
      load=$(gonic_service_property Unit LoadState s) || return $?
      active=$(gonic_service_property Unit ActiveState s) || return $?
      commands=$(gonic_service_property Service ExecStart 'a(sasbttttuii)') || return $?
      [[ "$load" == '"loaded"' ]] || {
        msg_error 'gonic.service is not loaded' >&2
        return 65
      }
      case "$active" in
        '"active"' | '"inactive"' | '"failed"' | '"activating"' | '"deactivating"' | '"reloading"' | '"maintenance"' | '"refreshing"') ;;
        *)
          msg_error 'Invalid gonic.service ActiveState' >&2
          return 65
          ;;
      esac
    }
    gonic_service_matches() {
      # Only the reviewed space-separated constants are split, never native argv.
      jq -e --arg command "$1" 'length == 1 and
        .[0][0] == ($command | split(" ")[0]) and
        .[0][1] == ($command | split(" ")) and .[0][2] == false' <<< "$commands" > /dev/null
    }
    gonic_service_publish() {
      local current_identity
      cp -p -- "$unit" "$stage/original" || return $?
      cmp -s -- "$unit" "$stage/original" || return $?
      cp -p -- "$stage/original" "$stage/new" || return $?
      # These reviewed constants have no sed metacharacters except dots. The
      # byte-stream substitution preserves unrelated bytes and final-newline state.
      LC_ALL=C sed "s|^ExecStart=${selected//./\\.}$|ExecStart=$corrected|" "$stage/original" > "$stage/new" || return $?
      [[ -f "$unit" && ! -L "$unit" ]] || return 65
      current_identity=$(stat -c '%d:%i:%f:%u:%g:%s:%y:%z' -- "$unit") || return $?
      [[ "$current_identity" == "$identity" ]] || {
        msg_error 'gonic.service changed before publication' >&2
        return 65
      }
      cmp -s -- "$unit" "$stage/original" || return $?
      mv -T -- "$stage/new" "$unit" || return $?
    }
    gonic_service_reload() {
      systemctl daemon-reload || return $?
      gonic_service_read || return $?
      [[ "$fragment" == "\"$unit\"" && "$dropins" == '[]' ]] && gonic_service_matches "$corrected" || {
        msg_error 'gonic.service command readback differs after reload' >&2
        return 65
      }
      gonic_unit_changed=1
    }

    gonic_service_read || return $?
    [[ "$active" != '"active"' ]] || gonic_was_active=1
    if [[ "$fragment" == "\"$unit\"" && "$dropins" == '[]' ]]; then
      [[ -f "$unit" && ! -L "$unit" ]] || {
        msg_error 'Unsafe gonic.service fragment' >&2
        return 65
      }
      identity=$(stat -c '%d:%i:%f:%u:%g:%s:%y:%z' -- "$unit") || return $?
      count=$(jq -Rs --arg old "ExecStart=$old" --arg intermediate "ExecStart=$intermediate" '
        split("\n") | map(select(. == $old or . == $intermediate)) | length' "$unit") || return $?
      corrected_count=$(jq -Rs --arg line "ExecStart=$corrected" 'split("\n") | map(select(. == $line)) | length' "$unit") || return $?
      [[ "$((count + corrected_count))" -le 1 ]] || {
        msg_error 'Repeated stock ExecStart in gonic.service' >&2
        return 65
      }
      # A failed reload leaves corrected source with the previous loaded command.
      # Retry that required reload without rewriting already-corrected bytes.
      if [[ "$corrected_count" == 1 ]] && { gonic_service_matches "$old" || gonic_service_matches "$intermediate"; }; then
        gonic_service_reload
        return $?
      fi
      if [[ "$count" == 1 ]]; then
        if gonic_service_matches "$old"; then
          selected=$old
        elif gonic_service_matches "$intermediate"; then selected=$intermediate; fi
        if [[ -n "$selected" ]]; then
          # The matching effective command must also be the exact source line.
          jq -eRs --arg line "ExecStart=$selected" 'split("\n") | map(select(. == $line)) | length == 1' "$unit" > /dev/null || return 65
          stage=$(mktemp -d "${unit%/*}/.gonic-compat.XXXXXXXX") || return $?
          gonic_service_publish || status=$?
          rm -f -- "$stage/new" "$stage/original" || cleanup=$?
          if [[ "$cleanup" == 0 ]]; then rmdir -- "$stage" || cleanup=$?; fi
          [[ "$status" != 0 ]] || status=$cleanup
          [[ "$status" == 0 ]] || return "$status"
          gonic_service_reload
          return $?
        fi
      fi
    fi
    # This bounded check does not interpret variables or shell-wrapped commands.
    if jq -e 'any(.[][1][]; . == "-playlist-path" or . == "--playlist-path" or
      startswith("-playlist-path=") or startswith("--playlist-path="))' <<< "$commands" > /dev/null; then
      msg_error 'Correct the unsupported -playlist-path option in gonic.service and run systemctl daemon-reload before updating' >&2
      return 65
    fi
  }

  render_header
  check_container_storage
  check_container_resources

  if [[ ! -f /opt/gonic/gonic ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi

  local gonic_unit_changed=0 gonic_was_active=0
  gonic_service_compatibility || return $?
  if check_for_gh_release "gonic" "$var_lxc_git_repo"; then
    local SYS_ARCH
    SYS_ARCH=$(get_system_arch) || return $?
    [[ "$SYS_ARCH" == amd64 || "$SYS_ARCH" == arm64 ]] || return 65
    systemctl stop gonic
    fetch_and_deploy_gh_release "gonic" "$var_lxc_git_repo" "singlefile" "$CHECK_UPDATE_RELEASE" "/opt/gonic" "gonic-linux-${SYS_ARCH}-*" || return $?
    systemctl start gonic
    msg_ok "Updated successfully!"
  else
    local release_status=$?
    # The corrected unit applies even when the release check itself failed.
    if [[ "$gonic_unit_changed:$gonic_was_active" == 1:1 ]]; then
      systemctl restart gonic || return $?
    fi
    [[ "$release_status" == 1 ]] || return "$release_status"
  fi
  exit
}

# framework bootstrap
# shellcheck disable=SC1090
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "gonic" -- "$@"
