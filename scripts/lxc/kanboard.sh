#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2026 scripts-underground.org
# Author: Alex Indigo (alexindigo)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://github.com/kanboard/kanboard

# shellcheck disable=SC2034
APP="Kanboard"
var_tags="${var_tags:-kanban;productivity}"
var_cpu="${var_cpu:-1}"
var_ram="${var_ram:-512}"
var_disk="${var_disk:-2}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"
var_lxc_git_repo="${var_lxc_git_repo:-kanboard/kanboard}"

function install_script() {
  msg_info "Installing Dependencies"
  $STD apt install -y git php-fpm php-sqlite3 php-gd php-mbstring php-xml php-zip nginx
  msg_ok "Installed Dependencies"

  msg_info "Installing Kanboard"
  mkdir -p /var/www/html/kanboard
  clone_and_deploy_gh_commit "kanboard" "$var_lxc_git_repo" "main" "" "" /var/www/html/kanboard
  cp /var/www/html/kanboard/config.default.php /var/www/html/kanboard/config.php
  chown -R www-data:www-data /var/www/html/kanboard/data
  msg_ok "Installed Kanboard"

  msg_info "Configuring Nginx"
  cat << EOF > /etc/nginx/sites-available/default
server {
    listen 80 default_server;
    root /var/www/html/kanboard;
    index index.php;
    location / {
        try_files \$uri \$uri/ =404;
    }
    location ~ \.php\$ {
        fastcgi_pass unix:/var/run/php/php8.4-fpm.sock;
        fastcgi_index index.php;
        fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
        include fastcgi_params;
    }
}
EOF
  systemctl enable -q --now php8.4-fpm nginx
  msg_ok "Created Service"
}

function post_install_script() {
  msg_ok "Completed successfully!\n"
  echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
  echo -e "${INFO}${YW}Access it using the following URL:${CL}"
  echo -e "${GATEWAY}${BGN}http://${IP}${CL}"
  echo -e "${INFO}${YW}Default login: admin / admin${CL}"
}

function update_script() {
  # The framework maintenance lock serializes these hook-local journal helpers.
  # Keep the full set until every start and readback succeeds, including retries
  # whose Git tree already reached the requested revision.
  kanboard_recovery_file() {
    local path=$1 metadata uid mode links
    [[ -f "$path" && ! -L "$path" ]] || return 69
    metadata=$(stat -c '%u %a %h' -- "$path") || return $?
    read -r uid mode links <<< "$metadata" || return $?
    [[ "$uid/$mode/$links" == 0/600/1 ]] || return 69
  }

  kanboard_recovery_namespace() {
    local entry metadata uid mode
    for entry in / /var /var/lib /var/lib/scripts-underground "$recovery_dir"; do
      if [[ ! -e "$entry" && ! -L "$entry" ]]; then
        case "$entry" in
          /var/lib/scripts-underground | "$recovery_dir") mkdir -m 700 -- "$entry" || return $? ;;
          *) return 69 ;;
        esac
      fi
      [[ -d "$entry" && ! -L "$entry" ]] || return 69
      metadata=$(stat -c '%u %a' -- "$entry") || return $?
      read -r uid mode <<< "$metadata" || return $?
      [[ "$uid" == 0 && "$mode" =~ ^[0-7]{3,4}$ ]] || return 69
      (((8#$mode & 022) == 0)) || return 69
    done
    if [[ -e "$recovery_path" || -L "$recovery_path" ]]; then
      kanboard_recovery_file "$recovery_path" || return $?
    fi
    return 0
  }

  kanboard_recovery_load() {
    local candidate status
    restore_services=()
    kanboard_recovery_namespace || return $?
    [[ -e "$recovery_path" ]] || return 0
    # Compare exact bytes, including final newline and any NULs. Do not source
    # the journal or pass its bytes through Bash's lossy command substitution.
    for candidate in php8.4-fpm nginx both; do
      case "$candidate" in
        both) restore_services=(php8.4-fpm nginx) ;;
        *) restore_services=("$candidate") ;;
      esac
      if cmp -s -- "$recovery_path" <(printf '%s\n' kanboard-service-recovery-v1 "${restore_services[@]}"); then
        return 0
      else
        status=$?
        [[ "$status" == 1 ]] || return "$status"
      fi
    done
    restore_services=()
    return 69
  }

  kanboard_recovery_publish() {
    local stage status=0 cleanup_status=0
    ((${#restore_services[@]})) || return 0
    kanboard_recovery_namespace || return $?
    [[ ! -e "$recovery_path" && ! -L "$recovery_path" ]] || return 69
    stage=$(
      umask 077
      mktemp "$recovery_dir/.services.XXXXXXXX"
    ) || return $?
    if chmod 600 -- "$stage" && kanboard_recovery_file "$stage"; then
      printf '%s\n' kanboard-service-recovery-v1 "${restore_services[@]}" > "$stage" || status=$?
    else
      status=$?
    fi
    if [[ "$status" == 0 ]]; then sync -f "$stage" || status=$?; fi
    if [[ "$status" == 0 ]]; then
      if [[ -e "$recovery_path" || -L "$recovery_path" ]]; then
        status=69
      else
        mv -T -- "$stage" "$recovery_path" || status=$?
      fi
    fi
    if [[ "$status" == 0 ]]; then sync -f "$recovery_dir" || status=$?; fi
    if [[ "$status" != 0 ]]; then
      rm -f -- "$stage" || cleanup_status=$?
      if [[ "$cleanup_status" != 0 ]]; then
        msg_error "${APP} recovery stage cleanup failed (status $cleanup_status): $stage"
      fi
    fi
    return "$status"
  }

  kanboard_recovery_retire() {
    kanboard_recovery_namespace || return $?
    kanboard_recovery_file "$recovery_path" || return $?
    rm -- "$recovery_path" || return $?
    sync -f "$recovery_dir"
  }

  kanboard_restore_services() {
    local service state status restore_status=0
    ((${#restore_services[@]})) || return 0
    for service in "${restore_services[@]}"; do
      if systemctl start "$service"; then
        :
      else
        status=$?
        msg_error "${APP} restoration start of $service failed (status $status)"
        [[ "$restore_status" != 0 ]] || restore_status=$status
      fi
      if state=$(systemctl show --property=ActiveState --value "$service"); then
        if [[ "$state" != active ]]; then
          msg_error "${APP} restoration of $service did not reach active state: '$state'"
          [[ "$restore_status" != 0 ]] || restore_status=69
        fi
      else
        status=$?
        msg_error "${APP} restoration query for $service failed (status $status)"
        [[ "$restore_status" != 0 ]] || restore_status=$status
      fi
    done
    [[ "$restore_status" == 0 ]] || return "$restore_status"
    if kanboard_recovery_retire; then
      restore_services=()
    else
      status=$?
      msg_error "${APP} recovery journal retirement failed (status $status)"
      return "$status"
    fi
  }

  # Keep the owner inside the hook so frozen update bundles contain it. The
  # conditional caller makes every operation explicitly checked, including
  # recovery, while the subshell keeps the framework's working directory intact.
  kanboard_update_in_place() (
    local status=0 primary_status=0 restore_status=0 service state
    local recovery_dir=/var/lib/scripts-underground/kanboard-recovery
    local recovery_path="$recovery_dir/services"
    local -a restore_services=()
    cd /var/www/html/kanboard || return $?

    if kanboard_recovery_load; then
      kanboard_restore_services || return $?
    else
      status=$?
      msg_error "Cannot update ${APP}: invalid or unreadable recovery journal (status $status)"
      return "$status"
    fi

    if $STD git fetch origin main; then
      :
    else
      status=$?
      msg_error "${APP} fetch failed (status $status)"
      return "$status"
    fi
    if git diff --quiet HEAD origin/main; then
      msg_ok "${APP} is up to date"
      return 0
    else
      status=$?
      if [[ "$status" != 1 ]]; then
        msg_error "${APP} revision comparison failed (status $status)"
        return "$status"
      fi
    fi

    # Capture the entire restoration set before any stop: a failed native stop
    # can have partial effects. Inactive/failed services are not ours to start.
    for service in php8.4-fpm nginx; do
      if state=$(systemctl show --property=ActiveState --value "$service"); then
        case "$state" in
          active) restore_services+=("$service") ;;
          inactive | failed) ;;
          *)
            msg_error "Cannot update ${APP}: $service has unsupported ActiveState '$state'"
            return 69
            ;;
        esac
      else
        status=$?
        msg_error "${APP} state query for $service failed (status $status)"
        return "$status"
      fi
    done

    if kanboard_recovery_publish; then
      :
    else
      status=$?
      msg_error "${APP} recovery journal publication failed (status $status); no services stopped"
      return "$status"
    fi
    msg_info "Updating ${APP}"
    for service in "${restore_services[@]}"; do
      if systemctl stop "$service"; then
        :
      else
        primary_status=$?
        msg_error "${APP} stop of $service failed (status $primary_status)"
        break
      fi
    done
    if [[ "$primary_status" == 0 ]]; then
      # Apply exactly the revision compared above. A fast-forward that may not
      # overwrite ignored files leaves config.php, uploads and databases alone.
      if $STD git merge --ff-only --no-overwrite-ignore origin/main; then
        :
      else
        primary_status=$?
        msg_error "${APP} merge failed (status $primary_status)"
      fi
    fi

    kanboard_restore_services || restore_status=$?
    [[ "$primary_status" == 0 ]] || return "$primary_status"
    [[ "$restore_status" == 0 ]] || return "$restore_status"
    msg_ok "Updated successfully!"
  )

  render_header
  check_container_storage
  check_container_resources

  if [[ ! -d /var/www/html/kanboard ]]; then
    msg_error "No ${APP} Installation Found!"
    return 1
  fi

  local update_status=0
  kanboard_update_in_place || update_status=$?
  return "$update_status"
}

# framework bootstrap
# shellcheck disable=SC1090
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "kanboard" -- "$@"
