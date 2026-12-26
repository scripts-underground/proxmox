#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2021-2026 community-scripts ORG
# Author: tteck (tteckster)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://www.home-assistant.io/

# shellcheck disable=SC2034
APP="Podman Home Assistant"
var_tags="${var_tags:-podman;smart-home}"
var_cpu="${var_cpu:-2}"
var_ram="${var_ram:-2048}"
var_disk="${var_disk:-16}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"

function install_script() {
  PORTAINER_LATEST_VERSION=$(get_latest_github_release "portainer/portainer")
  PORTAINER_AGENT_LATEST_VERSION=$(get_latest_github_release "portainer/agent")

  if $STD mount | grep 'on / type zfs' > /dev/null && echo "ZFS"; then
    msg_info "Enabling ZFS support."
    mkdir -p /etc/containers
    cat << 'EOF' > /usr/local/bin/overlayzfsmount
#!/bin/sh
exec /bin/mount -t overlay overlay "$@"
EOF
    chmod +x /usr/local/bin/overlayzfsmount
    cat << 'EOF' > /etc/containers/storage.conf
[storage]
driver = "overlay"
runroot = "/run/containers/storage"
graphroot = "/var/lib/containers/storage"

[storage.options]
pull_options = {enable_partial_images = "false", use_hard_links = "false", ostree_repos=""}
mount_program = "/usr/local/bin/overlayzfsmount"

[storage.options.overlay]
mountopt = "nodev"
EOF
  fi

  msg_info "Installing Podman"
  $STD apt install -y podman
  systemctl enable -q --now podman.socket
  echo -e 'unqualified-search-registries=["docker.io"]' >> /etc/containers/registries.conf
  msg_ok "Installed Podman"

  mkdir -p /etc/containers/systemd

  read -r -p "${TAB3}Would you like to add Portainer? <y/N> " prompt
  if [[ ${prompt,,} =~ ^(y|yes)$ ]]; then
    msg_info "Installing Portainer $PORTAINER_LATEST_VERSION"
    podman volume create portainer_data > /dev/null
    cat << EOF > /etc/containers/systemd/portainer.container
[Unit]
Description=Portainer Container
After=network-online.target

[Container]
Image=docker.io/portainer/portainer-ce:latest
ContainerName=portainer
PublishPort=8000:8000
PublishPort=9443:9443
Volume=/run/podman/podman.sock:/var/run/docker.sock
Volume=portainer_data:/data

[Service]
Restart=always

[Install]
WantedBy=default.target multi-user.target
EOF
    systemctl daemon-reload
    $STD systemctl start portainer
    msg_ok "Installed Portainer $PORTAINER_LATEST_VERSION"
  else
    read -r -p "${TAB3}Would you like to add the Portainer Agent? <y/N> " prompt
    if [[ ${prompt,,} =~ ^(y|yes)$ ]]; then
      msg_info "Installing Portainer agent $PORTAINER_AGENT_LATEST_VERSION"
      cat << EOF > /etc/containers/systemd/portainer-agent.container
[Unit]
Description=Portainer Agent Container
After=network-online.target

[Container]
Image=docker.io/portainer/agent:latest
ContainerName=portainer_agent
PublishPort=9001:9001
Volume=/run/podman/podman.sock:/var/run/docker.sock
Volume=/var/lib/containers/storage/volumes:/var/lib/docker/volumes

[Service]
Restart=always

[Install]
WantedBy=default.target multi-user.target
EOF
      systemctl daemon-reload
      $STD systemctl start portainer-agent
      msg_ok "Installed Portainer Agent $PORTAINER_AGENT_LATEST_VERSION"
    fi
  fi

  msg_info "Pulling Home Assistant Image"
  $STD podman pull docker.io/homeassistant/home-assistant:stable
  msg_ok "Pulled Home Assistant Image"

  msg_info "Installing Home Assistant"
  $STD podman volume create hass_config
  cat << EOF > /etc/containers/systemd/homeassistant.container
[Unit]
Description=Home Assistant Container
After=network-online.target

[Container]
Image=docker.io/homeassistant/home-assistant:stable
ContainerName=homeassistant
Volume=/dev:/dev
Volume=hass_config:/config
Volume=/etc/localtime:/etc/localtime:ro
Volume=/etc/timezone:/etc/timezone:ro
Network=host

[Service]
Restart=always
TimeoutStartSec=300

[Install]
WantedBy=default.target multi-user.target
EOF
  systemctl daemon-reload
  $STD systemctl start homeassistant
  msg_ok "Installed Home Assistant"
}

function post_install_script() {
  msg_ok "Completed successfully!\n"
  echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
  echo -e "${INFO}${YW}Access it using the following URL:${CL}"
  echo -e "${GATEWAY}${BGN}http://${IP}:8123${CL}"
}

function update_script() {
  # These helpers stay inside the hook: frozen bundles copy only update_script.
  # The framework's maintenance owner already serializes this private intent.
  pha_error() {
    printf 'Podman update: %s\n' "$*" >&2
  }

  pha_unit_name() {
    local atom='([a-zA-Z0-9:_.-]|\\x[0-9a-fA-F]{2})'
    [[ ${#1} -le 255 && "$1" =~ ^${atom}+(@${atom}+)?\.service$ ]] || {
      pha_error 'missing or nonliteral service owner'
      return 69
    }
  }

  pha_service_ready() {
    local unit="$1" require_active="$2" state
    pha_unit_name "$unit" || return $?
    state=$(systemctl show --property=LoadState --value -- "$unit") || return $?
    [[ "$state" == loaded ]] || {
      pha_error "unit $unit is not loaded"
      return 69
    }
    if [[ "$require_active" == true ]]; then
      state=$(systemctl show --property=ActiveState --value -- "$unit") || return $?
      [[ "$state" == active ]] || {
        pha_error "unit $unit is not active"
        return 69
      }
    fi
  }

  pha_inspect() {
    local output
    # Project only ownership/image fields, never the complete environment/config.
    output=$(podman inspect --type container --format '{"infra":{{json .IsInfra}},"name":{{json .Name}},"reference":{{json .Config.Image}},"image":{{json .Image}},"pod":{{json .Pod}},"running":{{json .State.Running}},"unit":{{if .Config.Labels}}{{json (index .Config.Labels "PODMAN_SYSTEMD_UNIT")}}{{else}}""{{end}}}' -- "$1") || return $?
    jq -cse '
      def text: type == "string" and (explode | all(. > 32 and (. < 127 or . > 159)));
      if length == 1 then .[0] else error("one container required") end |
      if type == "object" and (.infra | type == "boolean") and
         (.name | type == "string" and test("^[a-zA-Z0-9][a-zA-Z0-9_.-]*$")) and
         (.running | type == "boolean") and (.unit | text) and
         (.pod | type == "string" and (. == "" or test("^[a-f0-9]{64}$"))) and
         (.reference | text and length > 0 and (startswith("-") | not)) and
         (.image | type == "string" and test("^(sha256:)?[a-f0-9]{64}$"))
      then . else error("invalid container projection") end
    ' <<< "$output" || {
      pha_error "invalid inspection for $1"
      return 69
    }
  }

  pha_workload() {
    local observation="$1" pod unit infra_id infra owner member
    pod=$(jq -r '.pod' <<< "$observation") || return $?
    unit=$(jq -r '.unit' <<< "$observation") || return $?
    owner="$unit" member=''
    if [[ -n "$pod" ]]; then
      infra_id=$(podman pod inspect --format '{{json .InfraContainerID}}' -- "$pod") || return $?
      infra_id=$(jq -rse 'if length == 1 and (.[0] | type == "string" and test("^[a-f0-9]{64}$")) then .[0] else error("missing infra container") end' <<< "$infra_id") || return 69
      infra=$(pha_inspect "$infra_id") || return $?
      jq -e --arg pod "$pod" '.infra == true and .pod == $pod' <<< "$infra" > /dev/null || return 69
      owner=$(jq -r '.unit' <<< "$infra") || return $?
      [[ "$unit" == "$owner" ]] || member="$unit"
    fi
    pha_unit_name "$owner" || return $?
    jq -c --arg owner "$owner" --arg member "$member" '{name,reference,image,running,owner:$owner,member:$member}' <<< "$observation"
  }

  pha_intent_namespace() {
    local entry metadata uid mode
    for entry in / /var /var/lib /var/lib/scripts-underground; do
      if [[ ! -e "$entry" && ! -L "$entry" ]]; then mkdir -m 700 -- "$entry" || return $?; fi
      [[ -d "$entry" && ! -L "$entry" ]] || return 69
      metadata=$(stat -c '%u %a' -- "$entry") || return $?
      read -r uid mode <<< "$metadata"
      [[ "$uid" == 0 && "$mode" =~ ^[0-7]{3,4}$ ]] || return 69
      (((8#$mode & 022) == 0)) || return 69
    done
    if [[ -e "$pha_intent_path" || -L "$pha_intent_path" ]]; then
      [[ -f "$pha_intent_path" && ! -L "$pha_intent_path" ]] || return 69
      metadata=$(stat -c '%u %a' -- "$pha_intent_path") || return $?
      read -r uid mode <<< "$metadata"
      [[ "$uid/$mode" == 0/600 ]] || return 69
    fi
  }

  pha_validate_intent() {
    local document rows row owner member status
    document=$(jq -cse '
      def text: type == "string" and (explode | all(. > 32 and (. < 127 or . > 159)));
      if length == 1 then .[0] else error("one intent required") end |
      if type == "object" and keys == ["schema","workloads"] and .schema == 1 and
         (.workloads | type == "array" and length > 0) and
         all(.workloads[]; type == "object" and keys == ["member","name","owner","reference"] and
           (.name | type == "string" and test("^[a-zA-Z0-9][a-zA-Z0-9_.-]*$")) and
           (.reference | text and length > 0 and (startswith("-") | not)) and
           (.owner | text and length > 0) and (.member | text)) and
         ((.workloads | map(.name) | unique | length) == (.workloads | length)) and
         all(.workloads[]; .member == "" or .member != .owner) and
         (.workloads | map(select(.member != "")) | group_by(.member) |
           all(.[]; (map(.owner) | unique | length) == 1))
      then . else error("invalid update intent") end
    ' -- "$@") || {
      status=$?
      case "$status" in 1 | 4 | 5) return 69 ;; *) return "$status" ;; esac
    }
    rows=$(jq -c '.workloads[]' <<< "$document") || return $?
    while IFS= read -r row; do
      owner=$(jq -r '.owner' <<< "$row") || return $?
      member=$(jq -r '.member' <<< "$row") || return $?
      pha_unit_name "$owner" || return $?
      if [[ -n "$member" ]]; then pha_unit_name "$member" || return $?; fi
    done <<< "$rows"
    printf '%s\n' "$document"
  }

  pha_read_intent() {
    pha_intent_namespace || return $?
    if [[ ! -e "$pha_intent_path" ]]; then
      printf '%s\n' '{"schema":1,"workloads":[]}'
      return 0
    fi
    # Parse the file directly: Bash command substitution would discard raw NULs
    # from an invalid record before the JSON validator could reject them.
    pha_validate_intent "$pha_intent_path"
  }

  pha_publish_intent() {
    local candidate="$1" current stage status=0 cleanup_status=0
    # Refuse a changed/foreign record, including disappearance since admission.
    current=$(pha_read_intent) || return $?
    jq -e --argjson expected "$pha_intent" '. == $expected' <<< "$current" > /dev/null || return 69
    candidate=$(pha_validate_intent <<< "$candidate") || return $?
    stage=$(mktemp "${pha_intent_path%/*}/.podman-homeassistant-update.XXXXXXXX") || return $?
    printf '%s\n' "$candidate" > "$stage" || status=$?
    if ((status == 0)); then chmod 600 -- "$stage" || status=$?; fi
    if ((status == 0)); then chown 0:0 -- "$stage" || status=$?; fi
    if ((status == 0)); then mv -fT -- "$stage" "$pha_intent_path" || status=$?; fi
    if ((status == 0)); then
      pha_intent="$candidate"
    else
      rm -f -- "$stage" || cleanup_status=$?
      if ((cleanup_status != 0)); then pha_error "cannot remove incomplete intent $stage (status $cleanup_status)"; fi
    fi
    return "$status"
  }

  pha_retire_group() {
    local remaining current count
    remaining=$(jq -c --arg owner "$1" '.workloads |= map(select(.owner != $owner))' <<< "$pha_intent") || return $?
    count=$(jq -r '.workloads | length' <<< "$remaining") || return $?
    if [[ "$count" != 0 ]]; then
      pha_publish_intent "$remaining" || return $?
    else
      current=$(pha_read_intent) || return $?
      jq -e --argjson expected "$pha_intent" '. == $expected' <<< "$current" > /dev/null || return 69
      rm -- "$pha_intent_path" || return $?
      pha_intent="$remaining"
    fi
  }

  pha_current_workload() {
    local expected="$1" allow_missing="$2" name observation status
    name=$(jq -r '.name' <<< "$expected") || return $?
    if podman container exists -- "$name"; then
      observation=$(pha_inspect "$name") || return $?
    else
      status=$?
      [[ "$status" == 1 ]] || return "$status"
      if [[ "$allow_missing" == true ]]; then
        printf 'null\n'
        return 0
      fi
      pha_error "selected container $name is missing"
      return 69
    fi
    jq -e --arg name "$name" '.infra == false and .name == $name' <<< "$observation" > /dev/null || return 69
    observation=$(pha_workload "$observation") || return $?
    jq -e --argjson expected "$expected" '{name,reference,owner,member} == $expected' <<< "$observation" > /dev/null || {
      pha_error "container $name reference or ownership changed"
      return 69
    }
    printf '%s\n' "$observation"
  }

  pha_image_current() {
    # Both IDs have already passed their native projection's scalar validation.
    # A false value is data, distinct from a failed comparison command.
    jq -cr --arg target "$2" '.running == true and (.image | ltrimstr("sha256:")) == ($target | ltrimstr("sha256:"))' <<< "$1"
  }

  pha_verify_workload() {
    local current matches name
    current=$(pha_current_workload "$1" false) || return $?
    matches=$(pha_image_current "$current" "$2") || return $?
    if [[ "$matches" != true ]]; then
      name=$(jq -r '.name' <<< "$1") || return $?
      pha_error "container $name is not running the selected pulled image"
      return 69
    fi
  }

  pha_update_group() {
    local owner="$1" row name reference member current candidate image matches row_owner require_active changed=false status=0 result
    local group='[]'
    local -a names=() references=() members=()
    local -A targets=() seen_members=() name_references=()
    pha_service_ready "$owner" false || return $?
    # Admit the whole group before publishing intent or pulling any image.
    for name in "${pha_names[@]}"; do
      row="${pha_rows[$name]}"
      row_owner=$(jq -r '.owner' <<< "$row") || return $?
      [[ "$row_owner" == "$owner" ]] || continue
      names+=("$name")
      group=$(jq -c --argjson row "$row" '. + [$row]' <<< "$group") || return $?
      member=$(jq -r '.member' <<< "$row") || return $?
      if [[ -n "$member" ]]; then
        require_active=true
        [[ ${pha_saved[$name]:-false} != true ]] || require_active=false
        pha_service_ready "$member" "$require_active" || return $?
        if [[ -z ${seen_members[$member]+present} ]]; then
          members+=("$member")
          seen_members[$member]=1
        fi
      fi
      current=$(pha_current_workload "$row" "${pha_saved[$name]:-false}") || return $?
      if [[ ${pha_saved[$name]:-false} != true ]]; then
        jq -e '.running == true' <<< "$current" > /dev/null || return 69
      fi
      reference=$(jq -r '.reference' <<< "$row") || return $?
      name_references[$name]="$reference"
      if [[ -z ${targets[$reference]+present} ]]; then
        references+=("$reference")
        targets[$reference]=''
      fi
    done
    candidate=$(jq -c --argjson group "$group" --argjson order "$pha_order" '
      reduce $group[] as $row (.;
        if any(.workloads[]; .name == $row.name) then . else .workloads += [$row] end) |
      .workloads |= sort_by(.name as $name | $order | index($name))
    ' <<< "$pha_intent") || return $?
    pha_publish_intent "$candidate" || return $?
    for reference in "${references[@]}"; do
      podman pull -- "$reference" || return $?
      image=$(podman inspect --type image --format '{{json .Id}}' -- "$reference") || return $?
      image=$(jq -rse 'if length == 1 and (.[0] | type == "string" and test("^(sha256:)?[a-f0-9]{64}$")) then .[0] else error("invalid pulled image ID") end' <<< "$image") || return 69
      targets[$reference]="${image#sha256:}"
    done
    # Re-resolve every identity after pulls; never act on a stale label/reference.
    for name in "${names[@]}"; do
      row="${pha_rows[$name]}"
      current=$(pha_current_workload "$row" "${pha_saved[$name]:-false}") || return $?
      reference="${name_references[$name]}"
      if [[ "$current" == null ]]; then
        changed=true
      else
        if [[ ${pha_saved[$name]:-false} != true ]]; then
          jq -e '.running == true' <<< "$current" > /dev/null || return 69
        fi
        matches=$(pha_image_current "$current" "${targets[$reference]}") || return $?
        [[ "$matches" == true ]] || changed=true
      fi
    done
    if [[ "$changed" == true ]]; then
      systemctl restart -- "$owner" || return $?
      # Ordinary start joins the members' startup jobs after the pod job finishes.
      for member in "${members[@]}"; do
        if systemctl start -- "$member"; then :; else
          result=$?
          pha_error "member $member start failed (status $result)"
          ((status != 0)) || status=$result
        fi
      done
    fi
    for name in "${names[@]}"; do
      row="${pha_rows[$name]}"
      reference="${name_references[$name]}"
      if pha_verify_workload "$row" "${targets[$reference]}"; then :; else
        result=$?
        pha_error "container $name readback failed (status $result)"
        ((status != 0)) || status=$result
      fi
    done
    for member in "$owner" "${members[@]}"; do
      if pha_service_ready "$member" true; then :; else
        result=$?
        ((status != 0)) || status=$result
      fi
    done
    ((status == 0)) || return "$status"
    pha_retire_group "$owner" || return $?
    if [[ "$changed" == true ]]; then msg_ok "Updated containers owned by $owner"; else msg_ok "Containers owned by $owner are unchanged"; fi
  }

  pha_admit_pod_owner() {
    local pod="$1" owner="$2"
    if [[ -n ${pha_pod_owners[$pod]+present} && "${pha_pod_owners[$pod]}" != "$owner" ]]; then
      pha_error "pod $pod has contradictory service owners"
      return 69
    fi
    pha_pod_owners[$pod]="$owner"
  }

  pha_admit_selection() {
    local selection="$1" line id observation is_infra pod row name owner previous result unclassifiable=false
    local -a ids=() words=()
    local -A pha_pod_owners=() unresolved_pods=()
    # Complete native ownership admission before any group can publish or act.
    # Pod IDs are observations for this invocation, never persistent identities.
    # A zero return admits independent groups; pha_admission_status still keeps
    # the first classified failure for the batch's final status.
    # read -a performs only delimiter splitting, never pathname expansion.
    while IFS= read -r line; do
      IFS=$' \t\r' read -r -a words <<< "$line"
      ids+=("${words[@]}")
    done <<< "$selection"
    for id in "${ids[@]}"; do
      if observation=$(pha_inspect "$id"); then :; else
        result=$?
        pha_error "selection $id inspection failed (status $result)"
        ((pha_admission_status != 0)) || pha_admission_status=$result
        unclassifiable=true
        continue
      fi
      is_infra=$(jq -r '.infra' <<< "$observation") || return $?
      pod=$(jq -r '.pod' <<< "$observation") || return $?
      if [[ "$is_infra" == true ]]; then
        pha_infra_count=$((pha_infra_count + 1))
        owner=$(jq -r '.unit' <<< "$observation") || return $?
        if [[ -z "$pod" ]]; then
          pha_error "infra selection $id has no pod identity"
          ((pha_admission_status != 0)) || pha_admission_status=69
          unclassifiable=true
        elif pha_unit_name "$owner"; then
          if pha_admit_pod_owner "$pod" "$owner"; then :; else
            result=$?
            ((pha_admission_status != 0)) || pha_admission_status=$result
            unclassifiable=true
          fi
        else
          result=$?
          ((pha_admission_status != 0)) || pha_admission_status=$result
          unresolved_pods[$pod]=1
        fi
        continue
      fi
      name=$(jq -r '.name' <<< "$observation") || return $?
      if row=$(pha_workload "$observation"); then :; else
        result=$?
        pha_error "container $name owner resolution failed (status $result)"
        ((pha_admission_status != 0)) || pha_admission_status=$result
        if [[ -n "$pod" ]]; then unresolved_pods[$pod]=1; else unclassifiable=true; fi
        continue
      fi
      row=$(jq -c '{name,reference,owner,member}' <<< "$row") || return $?
      name=$(jq -r '.name' <<< "$row") || return $?
      owner=$(jq -r '.owner' <<< "$row") || return $?
      if [[ -n "$pod" ]]; then
        if pha_admit_pod_owner "$pod" "$owner"; then :; else
          result=$?
          ((pha_admission_status != 0)) || pha_admission_status=$result
          unclassifiable=true
        fi
      fi
      if [[ -n ${pha_rows[$name]+present} ]]; then
        if jq -e --argjson previous "${pha_rows[$name]}" '. == $previous' <<< "$row" > /dev/null; then continue; fi
        previous=$(jq -r '.owner' <<< "${pha_rows[$name]}") || return $?
        pha_blocked[$previous]=1 pha_blocked[$owner]=1
        pha_error "selection $name conflicts with its retained identity"
        ((pha_admission_status != 0)) || pha_admission_status=69
        continue
      fi
      pha_names+=("$name") pha_rows[$name]="$row"
      if [[ -z ${pha_seen_owners[$owner]+present} ]]; then
        pha_owners+=("$owner")
        pha_seen_owners[$owner]=1
      fi
    done
    for pod in "${!unresolved_pods[@]}"; do
      if [[ -n ${pha_pod_owners[$pod]+present} ]]; then
        owner="${pha_pod_owners[$pod]}"
        pha_blocked[$owner]=1
        pha_error "owner $owner blocked by incomplete pod $pod selection"
      else
        pha_error "pod $pod has no completed service-owner observation"
        unclassifiable=true
      fi
    done
    if [[ "$unclassifiable" == true ]]; then
      pha_error 'selection ownership is incomplete; no image or service work admitted'
      return "$pha_admission_status"
    fi
    return 0
  }

  pha_update_containers() {
    local pha_intent_path=/var/lib/scripts-underground/podman-homeassistant-update.json
    local pha_intent pha_order saved_rows selection row name owner result status=0 tool
    local pha_admission_status=0 pha_infra_count=0
    local -a pha_names=() pha_owners=()
    local -A pha_rows=() pha_saved=() pha_seen_owners=() pha_blocked=()
    for tool in podman systemctl jq stat mkdir mktemp chmod chown mv rm; do
      command -v "$tool" > /dev/null || {
        pha_error "required command $tool is unavailable"
        return 69
      }
    done
    pha_intent=$(pha_read_intent) || {
      result=$?
      pha_error "cannot read private intent $pha_intent_path (status $result)"
      return "$result"
    }
    msg_info "Updating ${APP} LXC"
    $STD apt update || return $?
    $STD apt upgrade -y || return $?
    msg_ok "Updated successfully!"
    saved_rows=$(jq -c '.workloads[]' <<< "$pha_intent") || return $?
    if [[ -n "$saved_rows" ]]; then
      while IFS= read -r row; do
        name=$(jq -r '.name' <<< "$row") || return $?
        owner=$(jq -r '.owner' <<< "$row") || return $?
        pha_names+=("$name") pha_rows[$name]="$row" pha_saved[$name]=true
        if [[ -z ${pha_seen_owners[$owner]+present} ]]; then
          pha_owners+=("$owner")
          pha_seen_owners[$owner]=1
        fi
      done <<< "$saved_rows"
    fi
    if [[ -n "${1:-}" ]]; then selection="$1"; else selection=$(podman ps -q) || return $?; fi
    if pha_admit_selection "$selection"; then :; else
      result=$?
      ((pha_admission_status != 0)) || pha_admission_status=$result
      return "$pha_admission_status"
    fi
    status=$pha_admission_status
    if pha_order=$(jq -cn '$ARGS.positional' --args "${pha_names[@]}"); then :; else
      result=$?
      ((status != 0)) || status=$result
      return "$status"
    fi
    msg_info "Updating All Containers"
    printf 'Podman update: %s infra container(s) supply pod ownership only.\n' "$pha_infra_count"
    for owner in "${pha_owners[@]}"; do
      [[ -z ${pha_blocked[$owner]+present} ]] || continue
      if pha_update_group "$owner"; then :; else
        result=$?
        pha_error "owner $owner update failed (status $result); unresolved intent: $pha_intent_path"
        ((status != 0)) || status=$result
      fi
    done
    return "$status"
  }

  header_info
  check_container_storage
  check_container_resources
  if [[ ! -f /etc/containers/systemd/homeassistant.container ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi
  UPD=$(msg_menu "Home Assistant Update Options" \
    "1" "Update system and containers" \
    "2" "Install HACS" \
    "3" "Install FileBrowser" \
    "4" "Remove ALL Unused Images")

  if [ "$UPD" == "1" ]; then
    pha_update_containers "${1:-}" || exit $?
    msg_ok "All containers updated."
    exit 0
  fi
  if [ "$UPD" == "2" ]; then
    msg_info "Installing Home Assistant Community Store (HACS)"
    $STD apt update
    cd /var/lib/containers/storage/volumes/hass_config/_data || exit
    $STD run_downloaded_script https://get.hacs.xyz bash
    msg_ok "Installed Home Assistant Community Store (HACS)"
    echo -e "\n Reboot Home Assistant and clear browser cache then Add HACS integration.\n"
    exit
  fi
  if [ "$UPD" == "3" ]; then
    msg_info "Installing FileBrowser"
    $STD run_downloaded_script https://raw.githubusercontent.com/filebrowser/get/master/get.sh bash
    $STD filebrowser config init -a '0.0.0.0'
    $STD filebrowser config set -a '0.0.0.0'
    $STD filebrowser users add admin community-scripts.org --perm.admin
    msg_ok "Installed FileBrowser"

    msg_info "Creating Service"
    cat << EOF > /etc/systemd/system/filebrowser.service
[Unit]
Description=Filebrowser
After=network-online.target

[Service]
User=root
WorkingDirectory=/root/
ExecStart=/usr/local/bin/filebrowser -r /

[Install]
WantedBy=default.target
EOF
    systemctl enable -q --now filebrowser
    msg_ok "Created Service"

    msg_ok "Completed successfully!\n"
    echo -e "FileBrowser should be reachable by going to the following URL.
         ${BL}http://$LOCAL_IP:8080${CL}   admin|community-scripts.org\n"
    exit
  fi
  if [ "$UPD" == "4" ]; then
    msg_info "Removing ALL Unused Images"
    podman image prune -a -f
    msg_ok "Removed ALL Unused Images"
    exit
  fi
}

# framework bootstrap
# shellcheck disable=SC1090
# Dynamic URL resolved at runtime - shellcheck cannot follow
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "podman-homeassistant" -- "$@"
