#!/usr/bin/env bash
# shellcheck disable=SC2034
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2021-2026 community-scripts ORG
# Author: MickLesk (CanbiZ)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE

function header_info {
  terminal_clear
  cat << "EOF"
    ____                                          __   _  ________   ____       __     __
   / __ \_________  _  ______ ___  ____  _  __   / /  | |/ / ____/  / __ \___  / /__  / /____
  / /_/ / ___/ __ \| |/_/ __ `__ \/ __ \| |/_/  / /   |   / /      / / / / _ \/ / _ \/ __/ _ \
 / ____/ /  / /_/ />  </ / / / / / /_/ />  <   / /___/   / /___   / /_/ /  __/ /  __/ /_/  __/
/_/   /_/   \____/_/|_/_/ /_/ /_/\____/_/|_|  /_____/_/|_\____/  /_____/\___/_/\___/\__/\___/

EOF
}

function lxc_delete_spinner() {
  local pid=$1
  local delay=0.1
  local spinstr='|/-\'
  while ps -p "$pid" > /dev/null; do
    printf " [%c]  " "$spinstr"
    spinstr=${spinstr#?}${spinstr%"${spinstr#?}"}
    sleep "$delay"
    printf "\r"
  done
  printf "    \r"
}

function wait_lxc_delete_child() {
  local pid=$1 status
  # Animation is cosmetic; only wait owns the child's result.
  lxc_delete_spinner "$pid" || true
  if wait "$pid"; then return 0; else
    status=$?
    return "$status"
  fi
}

function read_delete_state() {
  local state status
  if state=$(pct status "$1"); then :; else
    status=$?
    printf 'Container %s state query failed (status %s).\n' "$1" "$status" >&2
    return "$status"
  fi
  case "$state" in
    'status: running') printf running ;;
    'status: stopped') printf stopped ;;
    *)
      printf 'Unknown state for container %s: %s\n' "$1" "$state" >&2
      return 69
      ;;
  esac
}

function delete_container() {
  local container=$1 mode=$2 state config key value protected=0 answer='' pid status listing id rest
  if state=$(read_delete_state "$container"); then :; else
    status=$?
    return "$status"
  fi
  if config=$(pct config "$container"); then :; else
    status=$?
    printf 'Container %s config query failed (status %s).\n' "$container" "$status" >&2
    return "$status"
  fi
  while read -r key value; do
    [[ "$key" != protection: ]] || protected=$value
  done <<< "$config"
  if [[ "$protected" == 1 && "$mode" == a ]]; then
    printf 'Skipping protected container %s (auto mode).\n' "$container"
    return 0
  fi
  if [[ "$mode" != a ]]; then
    if read -rp "Delete container $container? (y/N): " answer && [[ "$answer" =~ ^[Yy]$ ]]; then :; else
      printf 'Skipping container %s.\n' "$container"
      return 0
    fi
    if [[ "$protected" == 1 ]]; then
      if read -rp "Container $container is PROTECTED. Delete anyway? (y/N): " answer && [[ "$answer" =~ ^[Yy]$ ]]; then :; else
        printf 'Skipping protected container %s.\n' "$container"
        return 0
      fi
    fi
  fi
  if [[ "$state" == running ]]; then
    printf 'Stopping container %s...\n' "$container"
    pct stop "$container" &
    pid=$!
    if wait_lxc_delete_child "$pid"; then :; else
      status=$?
      printf 'Container %s stop failed (status %s).\n' "$container" "$status" >&2
      return "$status"
    fi
    if state=$(read_delete_state "$container"); then :; else
      status=$?
      return "$status"
    fi
    if [[ "$state" != stopped ]]; then
      printf 'Container %s did not reach stopped state; deletion refused.\n' "$container" >&2
      return 69
    fi
    printf 'Container %s stopped.\n' "$container"
  fi
  printf 'Deleting container %s...\n' "$container"
  pct destroy "$container" -f &
  pid=$!
  if wait_lxc_delete_child "$pid"; then :; else
    status=$?
    printf 'Container %s destroy failed (status %s).\n' "$container" "$status" >&2
    return "$status"
  fi
  if listing=$(pct list); then :; else
    status=$?
    printf 'Container %s deletion readback failed (status %s).\n' "$container" "$status" >&2
    return "$status"
  fi
  while read -r id rest; do
    if [[ "$id" == "$container" ]]; then
      printf 'Container %s is still listed after destroy.\n' "$container" >&2
      return 69
    fi
  done <<< "$listing"
  printf 'Container %s deleted.\n' "$container"
}

function delete_selected_containers() {
  local mode=$1 container status=0 result
  shift
  for container in "$@"; do
    if delete_container "$container" "$mode"; then :; else
      result=$?
      [[ "$status" != 0 ]] || status=$result
      printf 'Failed to delete container %s (status %s).\n' "$container" "$result" >&2
      whiptail --title "Error" --msgbox "Failed to delete container $container (status $result)." 10 60 || true
    fi
  done
  header_info
  if [[ "$status" == 0 ]]; then
    printf 'Deletion process completed.\n'
  else
    printf 'Deletion process failed (first status %s).\n' "$status" >&2
  fi
  return "$status"
}

function lxc_delete_main() {
  local listing id state name config key value protected os choices mode=m status token
  local containers=() menu_items=("ALL" "Delete ALL containers" "OFF") selected_ids=()
  header_info
  echo "Loading..."
  if whiptail --backtitle "Proxmox VE Helper Scripts" --title "Proxmox VE LXC Deletion" --yesno "This will delete LXC containers. Proceed?" 10 58; then :; else
    printf 'Aborted by user.\n'
    return 0
  fi
  if listing=$(pct list); then :; else
    status=$?
    printf 'Container list query failed (status %s).\n' "$status" >&2
    return "$status"
  fi
  while read -r id state name; do
    [[ -n "$id" && "$id" != VMID ]] || continue
    if config=$(pct config "$id"); then :; else
      status=$?
      printf 'Container %s config query failed (status %s).\n' "$id" "$status" >&2
      return "$status"
    fi
    protected=No os=''
    while read -r key value; do
      case "$key" in
        protection:) [[ "$value" != 1 ]] || protected=Yes ;;
        ostype:) os=$value ;;
        hostname:) name=$value ;;
      esac
    done <<< "$config"
    containers+=("$id")
    printf -v value '%-10s %-10s %-10s %-10s' "$name" "$state" "$os" "$protected"
    menu_items+=("$id" "$value" "OFF")
  done <<< "$listing"
  if [[ "${#containers[@]}" == 0 ]]; then
    whiptail --title "LXC Container Delete" --msgbox "No LXC containers available!" 10 60 || true
    return 1
  fi
  if choices=$(whiptail --title "LXC Container Delete" --separate-output \
    --checklist "Select LXC containers to delete:\n\nNAME       STATUS     OS         PROTECTED" 25 70 15 \
    "${menu_items[@]}" 3>&2 2>&1 1>&3); then :; else return 0; fi
  if [[ -z "$choices" ]]; then
    whiptail --title "LXC Container Delete" --msgbox "No containers selected!" 10 60 || true
    return 1
  fi
  while IFS= read -r token; do
    if [[ "$token" == ALL ]]; then
      selected_ids=("${containers[@]}")
      break
    fi
    if [[ " ${containers[*]} " != *" $token "* || -z "$token" ]]; then
      printf 'Invalid container selection: %s\n' "$token" >&2
      return 65
    fi
    selected_ids+=("$token")
  done <<< "$choices"
  read -rp "Delete containers manually or automatically? (Default: manual) m/a: " mode || mode=m
  delete_selected_containers "${mode:-m}" "${selected_ids[@]}"
}

# framework bootstrap
# shellcheck disable=SC1090
# Dynamic URL resolved at runtime - shellcheck cannot follow
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/pve") 2> /dev/null

set -eEuo pipefail
YW=$(echo "\033[33m")
BL=$(echo "\033[36m")
RD=$(echo "\033[01;31m")
GN=$(echo "\033[1;92m")
CL=$(echo "\033[m")
TAB="  "
# shellcheck disable=SC2034
# Read by the framework - shellcheck cannot see the caller
CM="${TAB}✔️${TAB}${CL}"

if lxc_delete_main; then exit 0; else exit $?; fi
