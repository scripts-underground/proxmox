#!/usr/bin/env bash
# shellcheck disable=SC2046,SC2076,SC1090
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

set -eEuo pipefail

function header_info() {
  terminal_clear
  cat << "EOF"
    _______ __                     __                    ______     _
   / ____(_) /__  _______  _______/ /____  ____ ___     /_  __/____(_)___ ___
  / /_  / / / _ \/ ___/ / / / ___/ __/ _ \/ __ `__ \     / / / ___/ / __ `__ \
 / __/ / / /  __(__  ) /_/ (__  ) /_/  __/ / / / / /    / / / /  / / / / / / /
/_/   /_/_/\___/____/\__, /____/\__/\___/_/ /_/ /_/    /_/ /_/  /_/_/ /_/ /_/
                    /____/
EOF
}

function read_trim_state() {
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

function trim_lvm_usage() {
  local listing name percent rest
  if listing=$(lvs --noheadings -o lv_name,data_percent 2> /dev/null); then
    while read -r name percent rest; do
      if [[ "$name" == "vm-$1-disk-0" ]]; then
        printf '%s' "${percent//%/}"
        return 0
      fi
    done <<< "$listing"
  fi
  # Informational only: unavailable LVM data does not select the trim result.
  return 0
}

function trim_container() {
  local container=$1 name=$2 before_trim after_trim fstrim_output status=0 log_status
  header_info
  printf 'Trimming container %s.\n' "$container"
  before_trim=$(trim_lvm_usage "$container")
  printf 'Data before trim: %s\n' "${before_trim:-not available}"
  if fstrim_output=$(pct fstrim "$container" 2>&1); then :; else status=$?; fi
  printf 'fstrim result (status %s): %s\n' "$status" "$fstrim_output"
  if [[ "${fstrim_output,,}" == *"not supported"* ]]; then
    printf 'fstrim is not supported on this storage.\n'
  fi
  after_trim=$(trim_lvm_usage "$container")
  printf 'Data after trim: %s\n' "${after_trim:-not available}"
  if printf '%s | CTID=%s | Name=%s | Before=%s%% | After=%s%% | status=%s | fstrim: %s\n' \
    "$(date '+%Y-%m-%d %H:%M:%S')" "$container" "$name" "${before_trim:-N/A}" "${after_trim:-N/A}" "$status" "$fstrim_output" >> "$LOGFILE"; then :; else
    log_status=$?
    printf 'Container %s trim logging failed (status %s).\n' "$container" "$log_status" >&2
    [[ "$status" != 0 ]] || status=$log_status
  fi
  return "$status"
}

function restore_trim_start() {
  local container=$1 name=$2 answer='' state status
  read -rp "Stop LXC $container ($name) again after trim? [Y/n]: " answer || answer=''
  if [[ "$answer" =~ ^[Nn]$ ]]; then
    printf 'Leaving %s (%s) running as requested.\n' "$container" "$name"
    return 0
  fi
  printf 'Stopping temporarily started container %s.\n' "$container"
  if pct stop "$container"; then :; else
    status=$?
    return "$status"
  fi
  if state=$(read_trim_state "$container"); then :; else
    status=$?
    return "$status"
  fi
  if [[ "$state" != stopped ]]; then
    printf 'Container %s did not reach stopped state after trim.\n' "$container" >&2
    return 69
  fi
}

function trim_selected_container() {
  local container=$1 name=$2 start_selected=$3 config key value template=0 state
  local owned_start=0 status=0 cleanup_status
  if config=$(pct config "$container"); then :; else
    status=$?
    printf 'Container %s config query failed (status %s).\n' "$container" "$status" >&2
    return "$status"
  fi
  while read -r key value; do
    [[ "$key" != template: ]] || template=$value
  done <<< "$config"
  if [[ "$template" == 1 ]]; then
    printf 'Skipping container %s (template).\n' "$container"
    return 0
  fi
  if state=$(read_trim_state "$container"); then :; else
    status=$?
    return "$status"
  fi
  if [[ "$state" == stopped ]]; then
    if [[ "$start_selected" != 1 ]]; then
      printf 'Skipping container %s (not running, not selected to start).\n' "$container"
      return 0
    fi
    if pct start "$container"; then owned_start=1; else
      status=$?
      printf 'Container %s start failed (status %s).\n' "$container" "$status" >&2
      return "$status"
    fi
    if state=$(read_trim_state "$container"); then
      if [[ "$state" != running ]]; then
        printf 'Container %s did not reach running state after start.\n' "$container" >&2
        status=69
      fi
    else
      status=$?
    fi
  fi
  if [[ "$status" == 0 ]]; then
    if trim_container "$container" "$name"; then :; else
      status=$?
      printf 'Container %s trim failed (status %s).\n' "$container" "$status" >&2
    fi
  fi
  if [[ "$owned_start" == 1 ]]; then
    if restore_trim_start "$container" "$name"; then :; else
      cleanup_status=$?
      printf 'Container %s restoration failed (status %s); inspect its state.\n' "$container" "$cleanup_status" >&2
      [[ "$status" != 0 ]] || status=$cleanup_status
    fi
  fi
  if [[ "$status" == 0 ]]; then printf 'Container %s trimmed.\n' "$container"; fi
  return "$status"
}

function trim_selected_containers() {
  local line container state name start_selected result status=0
  for line in "${CTLINES[@]}"; do
    read -r container state name <<< "$line"
    if [[ " ${EXCLUDED[*]} " == *" $container "* ]]; then
      printf 'Skipping excluded container %s.\n' "$container"
      continue
    fi
    start_selected=0
    [[ " ${TO_START[*]} " != *" $container "* ]] || start_selected=1
    if trim_selected_container "$container" "$name" "$start_selected"; then :; else
      result=$?
      [[ "$status" != 0 ]] || status=$result
    fi
  done
  header_info
  if [[ "$status" == 0 ]]; then
    printf 'Finished, selected LXC containers trimmed.\n'
  else
    printf 'Container trimming failed (first status %s).\n' "$status" >&2
  fi
  printf 'Complete log: %s\n' "$LOGFILE"
  return "$status"
}

BL="\033[36m"
GN="\033[1;92m"
CL="\033[m"

# framework bootstrap
# shellcheck disable=SC1090
# Dynamic URL resolved at runtime - shellcheck cannot follow
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/pve") 2> /dev/null

LOGFILE="/var/log/fstrim.log"
touch "$LOGFILE"
chmod 600 "$LOGFILE"
echo -e "\n----- $(date '+%Y-%m-%d %H:%M:%S') | fstrim Run by $(whoami) on $(hostname) -----" >> "$LOGFILE"

header_info
echo "Loading..."

whiptail --backtitle "Proxmox VE Helper Scripts" \
  --title "About fstrim (LXC)" \
  --msgbox "The 'fstrim' command releases unused blocks back to the storage device. This only makes sense for containers on SSD, NVMe, Thin-LVM, or storage with discard/TRIM support.\n\nIf your root filesystem or container disks are on classic HDDs, thick LVM, or unsupported storage types, running fstrim will have no effect.\n\nRecommended:\n- Use fstrim only on SSD, NVMe, or thin-provisioned storage with discard enabled.\n- For ZFS, ensure 'autotrim=on' is set on your pool.\n" 16 88

ROOT_FS=$(df -Th "/" | awk 'NR==2 {print $2}')
if [ "$ROOT_FS" != "ext4" ]; then
  whiptail --backtitle "Proxmox VE Helper Scripts" \
    --title "Warning" \
    --yesno "Root filesystem is not ext4 ($ROOT_FS).\nContinue anyway?" 12 80 || exit 1
fi

NODE=$(hostname)
EXCLUDE_MENU=()
STOPPED_MENU=()
MAX_NAME_LEN=0
MAX_STAT_LEN=0

# Complete the native query before parsing its rows.
if container_list=$(pct list); then :; else
  result=$?
  printf 'Container list query failed (status %s).\n' "$result" >&2
  exit "$result"
fi
CTLINES=()
while IFS= read -r LINE; do
  read -r CTID STATUS NAME <<< "$LINE"
  [[ -n "$CTID" && "$CTID" != VMID ]] || continue
  CTLINES+=("$LINE")
done <<< "$container_list"

for LINE in "${CTLINES[@]}"; do
  read -r CTID STATUS NAME <<< "$LINE"
  ((${#NAME} > MAX_NAME_LEN)) && MAX_NAME_LEN=${#NAME}
  ((${#STATUS} > MAX_STAT_LEN)) && MAX_STAT_LEN=${#STATUS}
done

FMT="%-${MAX_NAME_LEN}s | %-${MAX_STAT_LEN}s"

for LINE in "${CTLINES[@]}"; do
  read -r CTID STATUS NAME <<< "$LINE"
  DESC=$(printf "$FMT" "$NAME" "$STATUS")
  EXCLUDE_MENU+=("$CTID" "$DESC" "OFF")
  if [[ "$STATUS" == "stopped" ]]; then
    STOPPED_MENU+=("$CTID" "$DESC" "OFF")
  fi
done

if excluded_containers_raw=$(whiptail --backtitle "Proxmox VE Helper Scripts" --separate-output \
  --title "Containers on $NODE" \
  --checklist "\nSelect containers to skip from trimming:\n" \
  20 $((MAX_NAME_LEN + MAX_STAT_LEN + 20)) 12 "${EXCLUDE_MENU[@]}" 3>&1 1>&2 2>&3); then
  mapfile -t EXCLUDED <<< "$excluded_containers_raw"
else
  exit 0
fi

TO_START=()
if [ ${#STOPPED_MENU[@]} -gt 0 ]; then
  for ((i = 0; i < ${#STOPPED_MENU[@]}; i += 3)); do
    CTID="${STOPPED_MENU[i]}"
    DESC="${STOPPED_MENU[i + 1]}"
    if [[ " ${EXCLUDED[*]} " =~ " $CTID " ]]; then
      continue
    fi
    header_info
    echo -e "${BL}[Info]${GN} Container $CTID ($DESC) is currently stopped.${CL}"
    read -rp "Temporarily start for fstrim? [y/N]: " answer || answer=''
    if [[ "$answer" =~ ^[Yy]$ ]]; then
      TO_START+=("$CTID")
    fi
  done
fi

if trim_selected_containers; then exit 0; else exit $?; fi
