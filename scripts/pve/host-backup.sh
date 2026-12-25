#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2021-2026 tteck
# Author: tteck (tteckster)
# License: MIT
# https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE

function header_info {
  terminal_clear
  cat << "EOF"
   __ __         __    ___           __
  / // /__  ___ / /_  / _ )___ _____/ /____ _____
 / _  / _ \(_-</ __/ / _  / _ `/ __/  '_/ // / _ \
/_//_/\___/___/\__/ /____/\_,_/\__/_/\_\\_,_/ .__/
                                           /_/
EOF
}

function backup_normalize_path() {
  local path=$1
  while [[ "$path" != / && "$path" == */ ]]; do path=${path%/}; done
  printf '%s' "$path"
}

function backup_join_path() {
  local parent status
  if parent=$(backup_normalize_path "$1"); then :; else
    status=$?
    return "$status"
  fi
  printf '%s/%s' "${parent%/}" "$2"
}

function publish_host_backup() {
  local partial=$1 final=${1%.partial} status=0
  mv -nT -- "$partial" "$final" || status=$?
  # An existing destination is not a failure to every version of mv -n.
  if [[ "$status" != 0 && ! -e "$final" && ! -L "$final" ]]; then
    printf 'Backup publication failed (status %s); partial retained at: %s\n' "$status" "$partial" >&2
    return "$status"
  fi
  if [[ -e "$partial" || -L "$partial" || ! -f "$final" ]]; then
    printf 'Backup publication incomplete; partial retained at: %s\n' "$partial" >&2
    return 69
  fi
  printf 'Backup archive: %s\n' "$final"
}

# The subshell scopes glob options to this selection, including hidden children.
function perform_backup() (
  local BACKUP_PATH DIR DIR_DASH BACKUP_FILE HOST_BACKUP prefix token index partial status host stamp
  local candidates=() CTID_MENU=() selected_directories=()
  local -A candidate_tokens=()
  if BACKUP_PATH=$(whiptail --backtitle "Proxmox VE Helper Scripts" --inputbox "\nDefaults to /root/\ne.g. /mnt/backups/" 11 68 --title "Directory to backup to:" 3>&1 1>&2 2>&3); then :; else return 0; fi
  if BACKUP_PATH=$(backup_normalize_path "${BACKUP_PATH:-/root/}"); then :; else
    status=$?
    return "$status"
  fi
  if [[ ! -d "$BACKUP_PATH" || ! -w "$BACKUP_PATH" ]]; then
    printf 'Backup destination must be an existing writable directory: %s\n' "$BACKUP_PATH" >&2
    return 69
  fi
  if DIR=$(whiptail --backtitle "Proxmox VE Helper Scripts" --inputbox "\nDefaults to /etc/\ne.g. /root/, /var/lib/pve-cluster/ etc." 11 68 --title "Directory to work in:" 3>&1 1>&2 2>&3); then :; else return 0; fi
  if DIR=$(backup_normalize_path "${DIR:-/etc/}"); then :; else
    status=$?
    return "$status"
  fi
  if [[ ! -d "$DIR" || ! -r "$DIR" || ! -x "$DIR" ]]; then
    printf 'Backup source must be an accessible directory: %s\n' "$DIR" >&2
    return 69
  fi
  if prefix=$(backup_join_path "$DIR" ''); then :; else
    status=$?
    return "$status"
  fi
  shopt -s nullglob dotglob
  candidates=("$prefix"*)
  if [[ "${#candidates[@]}" == 0 ]]; then
    printf 'No files or directories to back up in %s.\n' "$DIR"
    return 0
  fi
  for index in "${!candidates[@]}"; do
    token=$((index + 1))
    candidate_tokens["$token"]=${candidates[$index]}
    CTID_MENU+=("$token" "${candidates[$index]}" "OFF")
  done
  HOST_BACKUP=''
  while [[ -z "$HOST_BACKUP" ]]; do
    if HOST_BACKUP=$(whiptail --backtitle "Proxmox VE Host Backup" --title "Working in the ${DIR} directory" --separate-output --checklist \
      "\nSelect what files/directories to backup:\n" 16 90 6 "${CTID_MENU[@]}" 3>&1 1>&2 2>&3); then :; else return 0; fi
  done
  while IFS= read -r token; do
    if [[ ! "$token" =~ ^[1-9][0-9]*$ ]]; then
      printf 'Invalid backup selection token: %s\n' "$token" >&2
      return 65
    fi
    if [[ ! -v 'candidate_tokens[$token]' ]]; then
      printf 'Unknown backup selection token: %s\n' "$token" >&2
      return 65
    fi
    selected_directories+=("${candidate_tokens[$token]}")
  done <<< "$HOST_BACKUP"
  header_info
  printf 'This will create a backup in %s for:\n' "$BACKUP_PATH"
  printf '  %s\n' "${selected_directories[@]}"
  if read -rp "Press ENTER to continue..."; then :; else return 0; fi
  if host=$(hostname); then :; else
    status=$?
    return "$status"
  fi
  if stamp=$(date +%Y_%m_%d); then :; else
    status=$?
    return "$status"
  fi
  DIR_DASH=${DIR//\//-}
  BACKUP_FILE="${host}${DIR_DASH}backup-${stamp}.tar.gz.XXXXXXXX.partial"
  if prefix=$(backup_join_path "$BACKUP_PATH" "$BACKUP_FILE"); then :; else
    status=$?
    return "$status"
  fi
  if partial=$(mktemp -- "$prefix"); then :; else
    status=$?
    printf 'Unable to allocate backup archive (status %s).\n' "$status" >&2
    return "$status"
  fi
  header_info
  echo "Working..."
  if tar -czf "$partial" --absolute-names -- "${selected_directories[@]}"; then :; else
    status=$?
    printf 'Backup creation failed (status %s); partial retained at: %s\n' "$status" "$partial" >&2
    return "$status"
  fi
  if publish_host_backup "$partial"; then :; else
    status=$?
    return "$status"
  fi
  printf '\nFinished\n'
  printf '\nA backup is rendered ineffective when it remains stored on the host.\n'
)

# framework bootstrap
# shellcheck disable=SC1090
# Dynamic URL resolved at runtime - shellcheck cannot follow
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/pve") 2> /dev/null

# Main script execution loop
while true; do
  if (whiptail --backtitle "Proxmox VE Helper Scripts" --title "Proxmox VE Host Backup" --yesno "This will create backups for particular files and directories located within a designated directory. Proceed?" 10 88); then
    if perform_backup; then :; else exit $?; fi
  else
    break
  fi
done
