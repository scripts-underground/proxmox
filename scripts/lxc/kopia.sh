#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2026 scripts-underground.org
# Author: Alex Indigo (alexindigo)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://github.com/kopia/kopia

# shellcheck disable=SC2034
APP="Kopia"
var_tags="${var_tags:-backup}"
var_cpu="${var_cpu:-1}"
var_ram="${var_ram:-1024}"
var_disk="${var_disk:-8}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"
var_lxc_git_repo="${var_lxc_git_repo:-kopia/kopia}"

function install_script() {
  local KOPIA_ARCH
  KOPIA_ARCH=$(get_system_arch dpkg x64 arm64) || return $?
  [[ "$KOPIA_ARCH" == x64 || "$KOPIA_ARCH" == arm64 ]] || return 65
  mkdir -p /opt/kopia || return $?
  _gh_deploy_archive_binary "kopia" "$var_lxc_git_repo" "latest" "/opt/kopia/kopia" "kopia-*-linux-${KOPIA_ARCH}.tar.gz" "kopia" || return $?
  mkdir -p /opt/kopia/repository /opt/kopia/config

  msg_info "Creating Service"
  cat << EOF > /etc/systemd/system/kopia.service
[Unit]
Description=Kopia Repository Server
After=network.target

[Service]
Type=simple
User=root
Environment=KOPIA_PASSWORD=
ExecStart=/opt/kopia/kopia server start --address 0.0.0.0:80 --server-username kopia --server-password kopia --tls-generate-cert
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
  systemctl enable -q --now kopia
  msg_ok "Created Service"
}

function post_install_script() {
  msg_ok "Completed successfully!\n"
  echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
  echo -e "${INFO}${YW}Access the web UI at:${CL}"
  echo -e "${GATEWAY}${BGN}https://${IP}:80${CL}"
  echo -e "${INFO}${YW}Configure the UI login with --server-username and --server-password in kopia.service (defaults: kopia / kopia), then run: systemctl daemon-reload && systemctl restart kopia${CL}"
  echo -e "${INFO}${YW}Repository users and passwords are separate from the UI login.${CL}"
}

function update_script() {
  # Hook-local definitions survive the frozen bundle boundary. Only the exact
  # generated command is rewritten; systemd supplies configured argv as data.
  kopia_service_compatibility() {
    local -
    set +x
    local unit=/etc/systemd/system/kopia.service bus property fragment dropins load active commands
    local corrected='/opt/kopia/kopia server start --address 0.0.0.0:80 --server-username kopia --server-password kopia --tls-generate-cert'
    local old="$corrected --without-password" stage='' identity status=0 cleanup=0 count corrected_count

    kopia_service_property() {
      local value result=0
      value=$(busctl --system --json=short get-property org.freedesktop.systemd1 "$bus" "org.freedesktop.systemd1.$1" "$2" 2> /dev/null) || result=$?
      if [[ "$result" != 0 ]]; then
        msg_error "Cannot read kopia.service $2 (status=$result)" >&2
        return "$result"
      fi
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
        msg_error "Invalid kopia.service $2 property" >&2
        return 65
      }
    }
    kopia_service_read() {
      property=$(busctl --system --json=short call org.freedesktop.systemd1 /org/freedesktop/systemd1 org.freedesktop.systemd1.Manager GetUnit s kopia.service 2> /dev/null) || {
        status=$?
        msg_error "Cannot resolve kopia.service (status=$status)" >&2
        return "$status"
      }
      bus=$(jq -ers 'select(length == 1) | .[0] | select(.type == "o") | .data |
        select(type == "array" and length == 1) | .[0] |
        select(type == "string" and test("^/([A-Za-z0-9_]+/)*[A-Za-z0-9_]+$"))' <<< "$property" 2> /dev/null) || {
        msg_error 'Invalid systemd GetUnit response for kopia.service' >&2
        return 65
      }
      fragment=$(kopia_service_property Unit FragmentPath s) || return $?
      dropins=$(kopia_service_property Unit DropInPaths as) || return $?
      load=$(kopia_service_property Unit LoadState s) || return $?
      active=$(kopia_service_property Unit ActiveState s) || return $?
      commands=$(kopia_service_property Service ExecStart 'a(sasbttttuii)') || return $?
      [[ "$load" == '"loaded"' ]] || {
        msg_error 'kopia.service is not loaded' >&2
        return 65
      }
      case "$active" in
        '"active"' | '"inactive"' | '"failed"' | '"activating"' | '"deactivating"' | '"reloading"' | '"maintenance"' | '"refreshing"') ;;
        *)
          msg_error 'Invalid kopia.service ActiveState' >&2
          return 65
          ;;
      esac
    }
    kopia_service_matches() {
      # Only the reviewed space-separated constant is split, never native argv.
      jq -e --arg command "$1" 'length == 1 and
        .[0][0] == ($command | split(" ")[0]) and
        .[0][1] == ($command | split(" ")) and .[0][2] == false' <<< "$commands" > /dev/null
    }
    kopia_service_publish() {
      local current_identity
      cp -p -- "$unit" "$stage/original" || return $?
      cmp -s -- "$unit" "$stage/original" || return $?
      cp -p -- "$stage/original" "$stage/new" || return $?
      # Escape the dots in this reviewed constant; retain every unrelated byte.
      LC_ALL=C sed "s|^ExecStart=${old//./\\.}$|ExecStart=$corrected|" "$stage/original" > "$stage/new" || return $?
      [[ -f "$unit" && ! -L "$unit" ]] || return 65
      current_identity=$(stat -c '%d:%i:%f:%u:%g:%s:%y:%z' -- "$unit") || return $?
      [[ "$current_identity" == "$identity" ]] || {
        msg_error 'kopia.service changed before publication' >&2
        return 65
      }
      cmp -s -- "$unit" "$stage/original" || return $?
      mv -T -- "$stage/new" "$unit" || return $?
    }
    kopia_service_reload() {
      systemctl daemon-reload || return $?
      kopia_service_read || return $?
      [[ "$fragment" == "\"$unit\"" && "$dropins" == '[]' ]] && kopia_service_matches "$corrected" || {
        msg_error 'kopia.service command readback differs after reload' >&2
        return 65
      }
      kopia_unit_changed=1
    }

    kopia_service_read || return $?
    [[ "$active" != '"active"' ]] || kopia_was_active=1
    if [[ "$fragment" == "\"$unit\"" && "$dropins" == '[]' ]]; then
      [[ -f "$unit" && ! -L "$unit" ]] || {
        msg_error 'Unsafe kopia.service fragment' >&2
        return 65
      }
      identity=$(stat -c '%d:%i:%f:%u:%g:%s:%y:%z' -- "$unit") || return $?
      count=$(jq -Rs --arg old "ExecStart=$old" 'split("\n") | map(select(. == $old)) | length' "$unit") || return $?
      corrected_count=$(jq -Rs --arg line "ExecStart=$corrected" 'split("\n") | map(select(. == $line)) | length' "$unit") || return $?
      [[ "$((count + corrected_count))" -le 1 ]] || {
        msg_error 'Repeated stock ExecStart in kopia.service' >&2
        return 65
      }
      # Finish a prior failed reload without rewriting corrected source again.
      if [[ "$corrected_count" == 1 ]] && kopia_service_matches "$old"; then
        kopia_service_reload
        return $?
      fi
      if [[ "$count" == 1 ]] && kopia_service_matches "$old"; then
        stage=$(mktemp -d "${unit%/*}/.kopia-compat.XXXXXXXX") || return $?
        kopia_service_publish || status=$?
        rm -f -- "$stage/new" "$stage/original" || cleanup=$?
        if [[ "$cleanup" == 0 ]]; then rmdir -- "$stage" || cleanup=$?; fi
        [[ "$status" != 0 ]] || status=$cleanup
        [[ "$status" == 0 ]] || return "$status"
        kopia_service_reload
        return $?
      fi
    fi
    # Literal booleans only: no variable expansion or shell interpretation. Check
    # each command independently so an unrelated command cannot grant an exception.
    if jq -e 'def enabled($name): any(.[]; . == $name or
        . == ($name + "=true") or . == ($name + "=1") or . == ($name + "=t") or
        . == ($name + "=TRUE") or . == ($name + "=True") or . == ($name + "=T"));
      any(.[][1]; enabled("--without-password") and (enabled("--insecure") | not))' <<< "$commands" > /dev/null; then
      msg_error 'Correct the conflicting --without-password option in kopia.service and run systemctl daemon-reload before updating' >&2
      return 65
    fi
  }

  render_header
  check_container_storage
  check_container_resources

  if [[ ! -f /opt/kopia/kopia ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi

  local kopia_unit_changed=0 kopia_was_active=0
  kopia_service_compatibility || return $?
  if check_for_gh_release "kopia" "$var_lxc_git_repo"; then
    local KOPIA_ARCH
    KOPIA_ARCH=$(get_system_arch dpkg x64 arm64) || return $?
    [[ "$KOPIA_ARCH" == x64 || "$KOPIA_ARCH" == arm64 ]] || return 65
    systemctl stop kopia
    mkdir -p /opt/kopia || return $?
    _gh_deploy_archive_binary "kopia" "$var_lxc_git_repo" "$CHECK_UPDATE_RELEASE" "/opt/kopia/kopia" "kopia-*-linux-${KOPIA_ARCH}.tar.gz" "kopia" || return $?
    systemctl start kopia
    msg_ok "Updated successfully!"
  else
    local release_status=$?
    # The corrected unit applies even when the release check itself failed.
    if [[ "$kopia_unit_changed:$kopia_was_active" == 1:1 ]]; then
      systemctl restart kopia || return $?
    fi
    [[ "$release_status" == 1 ]] || return "$release_status"
  fi
  exit
}

# framework bootstrap
# shellcheck disable=SC1090
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "kopia" -- "$@"
