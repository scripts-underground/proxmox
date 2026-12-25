#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2199,SC2076,SC1090
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2021-2026 community-scripts ORG
# Author: tteck (tteckster) | MickLesk (CanbiZ)
# License: MIT
# https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE

function header_info() {
  terminal_clear
  cat << "EOF"
   ________                    __   _  ________
  / ____/ /__  ____ _____     / /  | |/ / ____/
 / /   / / _ \/ __ `/ __ \   / /   |   / /
/ /___/ /  __/ /_/ / / / /  / /___/   / /___
\____/_/\___/\__,_/_/ /_/  /_____/_/|_\____/
EOF
}

function clean_lxc_payload() {
  local status
  if [[ -e /etc/alpine-release ]]; then
    if apk cache clean; then :; else
      status=$?
      return "$status"
    fi
    if apk update; then :; else
      status=$?
      return "$status"
    fi
  else
    if apt -y autoclean; then :; else
      status=$?
      return "$status"
    fi
    if apt update; then :; else
      status=$?
      return "$status"
    fi
  fi
}

function read_clean_state() {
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

function restore_clean_start() {
  local state status
  printf 'Restoring temporarily started container %s.\n' "$1"
  if pct shutdown "$1" --timeout 60; then :; else
    status=$?
    return "$status"
  fi
  if state=$(read_clean_state "$1"); then :; else
    status=$?
    return "$status"
  fi
  if [[ "$state" != stopped ]]; then
    printf 'Container %s did not reach stopped state after shutdown.\n' "$1" >&2
    return 69
  fi
}

# With an empty interface name, a default route counts.
function clean_interface_ready() {
  local addresses line
  if [[ -z "$2" ]]; then
    for line in -4 -6; do
      addresses=$(pct exec "$1" -- ip "$line" route show default 2> /dev/null) || addresses=''
      [[ -z "$addresses" ]] || return 0
    done
    return 1
  fi
  addresses=$(pct exec "$1" -- ip -4 addr show dev "$2" 2> /dev/null) || addresses=''
  if [[ "$addresses" == *'inet '* ]]; then return 0; fi
  addresses=$(pct exec "$1" -- ip -6 addr show dev "$2" scope global 2> /dev/null) || addresses=''
  while IFS= read -r line; do
    if [[ "$line" == *'inet6 '* && ! "$line" =~ tentative|dadfailed ]]; then return 0; fi
  done <<< "$addresses"
  return 1
}

# A container that was just started has no address yet. Same probe and 20 tries
# as the installer, on any of its configured interfaces.
function wait_clean_network() {
  local container=$1 attempt interface
  shift
  [[ $# -gt 0 ]] || return 0
  for attempt in {1..20}; do
    for interface in "$@"; do
      if clean_interface_ready "$container" "$interface"; then return 0; fi
    done
    [[ "$attempt" == 20 ]] || sleep 1
  done
  printf 'Container %s got no network address after %s tries.\n' "$container" "$attempt" >&2
  return 69
}

function run_lxc_clean() {
  local container=$1 config key value os='' template=0 state payload
  local owned_start=0 status=0 cleanup_status interfaces=()
  if config=$(pct config "$container"); then :; else
    status=$?
    printf 'Container %s config query failed (status %s).\n' "$container" "$status" >&2
    return "$status"
  fi
  while read -r key value; do
    case "$key" in
      ostype:) os=$value ;;
      template:) template=$value ;;
      net[0-9]*:)
        if [[ ",$value" =~ ,name=([^,]+) ]]; then interfaces+=("${BASH_REMATCH[1]}"); fi
        # The guest sets this one up itself, maybe as part of a bridge or VLAN.
        if [[ ! ",$value" =~ ,ip6?=[0-9a-f] ]]; then interfaces+=(''); fi
        ;;
    esac
  done <<< "$config"
  if [[ "$template" == 1 || ! "$os" =~ ^(debian|ubuntu|alpine)$ ]]; then
    printf 'Skipping container %s (template or unsupported OS).\n' "$container"
    return 0
  fi
  if state=$(read_clean_state "$container"); then :; else
    status=$?
    return "$status"
  fi
  if [[ "$state" == stopped ]]; then
    if pct start "$container"; then owned_start=1; else
      status=$?
      printf 'Container %s start failed (status %s).\n' "$container" "$status" >&2
      return "$status"
    fi
    if state=$(read_clean_state "$container"); then
      if [[ "$state" != running ]]; then
        printf 'Container %s did not reach running state after start.\n' "$container" >&2
        status=69
      elif wait_clean_network "$container" "${interfaces[@]}"; then :; else
        status=$?
      fi
    else
      status=$?
    fi
  fi
  if [[ "$status" == 0 ]]; then
    header_info
    printf 'Cleaning package cache and refreshing package lists in container %s (%s).\n' "$container" "$os"
    if payload=$(declare -f clean_lxc_payload); then
      if pct exec "$container" -- bash -c "$payload"$'\n''clean_lxc_payload'; then :; else status=$?; fi
    else
      status=$?
    fi
    if [[ "$status" != 0 ]]; then
      printf 'Container %s package cleanup failed (status %s).\n' "$container" "$status" >&2
    fi
  fi
  if [[ "$owned_start" == 1 ]]; then
    if restore_clean_start "$container"; then :; else
      cleanup_status=$?
      printf 'Container %s restoration failed (status %s); inspect its state.\n' "$container" "$cleanup_status" >&2
      [[ "$status" != 0 ]] || status=$cleanup_status
    fi
  fi
  if [[ "$status" == 0 ]]; then printf 'Container %s cleaned.\n' "$container"; fi
  return "$status"
}

function clean_selected_containers() {
  local container status=0 result
  for container in "$@"; do
    if [[ " ${excluded_containers[*]} " == *" $container "* ]]; then
      printf 'Skipping excluded container %s.\n' "$container"
      continue
    fi
    if run_lxc_clean "$container"; then :; else
      result=$?
      [[ "$status" != 0 ]] || status=$result
    fi
  done
  header_info
  if [[ "$status" == 0 ]]; then
    printf 'Finished, selected containers cleaned.\n'
  else
    printf 'Container cleaning failed (first status %s).\n' "$status" >&2
  fi
  return "$status"
}

set -eEuo pipefail
BL="\033[36m"
RD="\033[01;31m"
# shellcheck disable=SC2034
# Read by the framework - shellcheck cannot see the caller
CM='\xE2\x9C\x94\033'
GN="\033[1;92m"
CL="\033[m"

# framework bootstrap
# shellcheck disable=SC1090
# Dynamic URL resolved at runtime - shellcheck cannot follow
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/pve") 2> /dev/null

header_info
echo "Loading..."

whiptail --backtitle "Proxmox VE Helper Scripts" --title "Proxmox VE LXC Cleaner" --yesno "This will clean package caches and refresh package lists on selected LXC Containers. Proceed?" 10 58 || exit 0

NODE=$(hostname)
EXCLUDE_MENU=()
CONTAINERS=()
MSG_MAX_LENGTH=0

if container_list=$(pct list); then :; else
  result=$?
  printf 'Container list query failed (status %s).\n' "$result" >&2
  exit "$result"
fi
while read -r TAG ITEM; do
  [[ -n "$TAG" && "$TAG" != VMID ]] || continue
  OFFSET=2
  ((${#ITEM} + OFFSET > MSG_MAX_LENGTH)) && MSG_MAX_LENGTH=${#ITEM}+OFFSET
  EXCLUDE_MENU+=("$TAG" "$ITEM " "OFF")
  CONTAINERS+=("$TAG")
done <<< "$container_list"

if excluded_raw=$(whiptail --backtitle "Proxmox VE Helper Scripts" --title "Containers on $NODE" --separate-output --checklist "\nSelect containers to skip from cleaning:\n" \
  16 $((MSG_MAX_LENGTH + 23)) 6 "${EXCLUDE_MENU[@]}" 3>&1 1>&2 2>&3); then
  mapfile -t excluded_containers <<< "$excluded_raw"
else
  exit 0
fi

if clean_selected_containers "${CONTAINERS[@]}"; then exit 0; else exit $?; fi
