#!/usr/bin/env bash
# shellcheck disable=SC2034
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2021-2026 community-scripts ORG
# Author: michelroegl-brunner
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE

# shellcheck disable=SC2034
# Read by the framework - shellcheck cannot see the caller
APP="OPNsense"
var_cpu="${var_cpu:-4}"
var_ram="${var_ram:-8192}"
var_disk="${var_disk:-10}"
var_wan_bridge="${var_wan_bridge:-vmbr1}"
# The vga image boots as a disk; the dvd ISO boots only from a CD drive
VM_URL="${VM_URL:-https://pkg.opnsense.org/releases/26.7/OPNsense-26.7-vga-amd64.img.bz2}"
VM_OSTYPE="${VM_OSTYPE:-other}"
VM_BIOS="${VM_BIOS:-seabios}"
VM_CLOUD_INIT="${VM_CLOUD_INIT:-no}"
VM_MEDIA="${VM_MEDIA:-installer}"

function header_info {
  terminal_clear
  cat << "EOF"
   ____  ____  _   __
  / __ \/ __ \/ | / /_______  ____  ________
 / / / / /_/ /  |/ / ___/ _ \/ __ \/ ___/ _ \
/ /_/ / ____/ /|  (__  )  __/ / / (__  )  __/
\____/_/   /_/ |_/____/\___/_/ /_/____/\___/

EOF
}

# Default and advanced settings both start from these values.
function vm_starting_settings() {
  VM_MACHINE="pc"
  VM_DISK_SIZE="${var_disk:-10}G"
  VM_DISK_CACHE="none"
  VM_HN="opnsense"
  VM_CPU="kvm64"
  VM_CORE_COUNT="${var_cpu:-4}"
  VM_RAM_SIZE="${var_ram:-8192}"
  # OPNsense makes the first network card LAN and the second WAN
  VM_BRG="vmbr0"
  VM_WAN_BRG="$var_wan_bridge"
  VM_MAC=""
  VM_VLAN=""
  VM_MTU=""
  # It also starts a DHCP server on LAN at first boot, so the user decides when.
  # Without this a reboot of the host would start it as well.
  VM_START="no"
  VM_ONBOOT="no"
}

function vm_default_settings() {
  VM_VMID=$(get_valid_nextid) || return $?
  echo -e "${CONTAINERID}${BOLD}${DGN}Virtual Machine ID: ${BGN}${VM_VMID}${CL}"
  echo -e "${CONTAINERTYPE}${BOLD}${DGN}Machine Type: ${BGN}i440fx${CL}"
  echo -e "${DISKSIZE}${BOLD}${DGN}Disk Size: ${BGN}${VM_DISK_SIZE}${CL}"
  echo -e "${DISKSIZE}${BOLD}${DGN}Disk Cache: ${BGN}None${CL}"
  echo -e "${HOSTNAME}${BOLD}${DGN}Hostname: ${BGN}${VM_HN}${CL}"
  echo -e "${OS}${BOLD}${DGN}CPU Model: ${BGN}KVM64${CL}"
  echo -e "${CPUCORE}${BOLD}${DGN}CPU Cores: ${BGN}${VM_CORE_COUNT}${CL}"
  echo -e "${RAMSIZE}${BOLD}${DGN}RAM Size: ${BGN}${VM_RAM_SIZE}${CL}"
  echo -e "${BRIDGE}${BOLD}${DGN}LAN Bridge: ${BGN}${VM_BRG}${CL}"
  echo -e "${BRIDGE}${BOLD}${DGN}WAN Bridge: ${BGN}${VM_WAN_BRG}${CL}"
  echo -e "${MACADDRESS}${BOLD}${DGN}VM_MAC Address: ${BGN}Auto-generated${CL}"
  echo -e "${VLANTAG}${BOLD}${DGN}VM_VLAN: ${BGN}Default${CL}"
  echo -e "${DEFAULT}${BOLD}${DGN}Interface VM_MTU Size: ${BGN}Default${CL}"
  echo -e "${GATEWAY}${BOLD}${DGN}Start VM when completed: ${BGN}no${CL}"
  echo -e "${CREATING}${BOLD}${DGN}Creating a OPNsense VM using the above default settings${CL}"
}

function vm_advanced_settings() {
  local id_status
  [ -n "${VM_VMID:-}" ] || VM_VMID=$(get_valid_nextid) || return $?
  while true; do
    if VM_VMID=$(whiptail --backtitle "Proxmox VE Helper Scripts" --inputbox "Set Virtual Machine ID" 8 58 "$VM_VMID" --title "VIRTUAL VM_MACHINE ID" --cancel-button Exit-Script 3>&1 1>&2 2>&3); then
      if [ -z "$VM_VMID" ]; then
        VM_VMID=$(get_valid_nextid) || return $?
      fi
      id_status=0
      vm_id_available "$VM_VMID" || id_status=$?
      if [ "$id_status" -eq 1 ]; then
        echo -e "${CROSS}${RD} ID $VM_VMID is already in use${CL}"
        sleep 2
        continue
      elif [ "$id_status" -ne 0 ]; then
        return "$id_status"
      fi
      echo -e "${CONTAINERID}${BOLD}${DGN}Virtual Machine ID: ${BGN}$VM_VMID${CL}"
      break
    else
      exit_script
    fi
  done

  if MACH=$(whiptail --backtitle "Proxmox VE Helper Scripts" --title "VM_MACHINE TYPE" --radiolist --cancel-button Exit-Script "Choose Type" 10 58 2 \
    "i440fx" "Machine i440fx" ON \
    "q35" "Machine q35" OFF \
    3>&1 1>&2 2>&3); then
    if [ "$MACH" = q35 ]; then
      echo -e "${CONTAINERTYPE}${BOLD}${DGN}Machine Type: ${BGN}$MACH${CL}"
      VM_MACHINE="q35"
    else
      echo -e "${CONTAINERTYPE}${BOLD}${DGN}Machine Type: ${BGN}$MACH${CL}"
      VM_MACHINE="pc"
    fi
  else
    exit_script
  fi

  if VM_DISK_CACHE=$(whiptail --backtitle "Proxmox VE Helper Scripts" --title "DISK CACHE" --radiolist "Choose" --cancel-button Exit-Script 10 58 2 \
    "0" "None (Default)" ON \
    "1" "Write Through" OFF \
    3>&1 1>&2 2>&3); then
    if [ "$VM_DISK_CACHE" = "1" ]; then
      echo -e "${DISKSIZE}${BOLD}${DGN}Disk Cache: ${BGN}Write Through${CL}"
      VM_DISK_CACHE="writethrough"
    else
      echo -e "${DISKSIZE}${BOLD}${DGN}Disk Cache: ${BGN}None${CL}"
      VM_DISK_CACHE="none"
    fi
  else
    exit_script
  fi

  if VM_NAME=$(whiptail --backtitle "Proxmox VE Helper Scripts" --inputbox "Set Hostname" 8 58 opnsense --title "HOSTNAME" --cancel-button Exit-Script 3>&1 1>&2 2>&3); then
    if [ -z "$VM_NAME" ]; then
      VM_HN="opnsense"
    else
      VM_HN=$(echo "${VM_NAME,,}" | tr -d ' ')
    fi
    echo -e "${HOSTNAME}${BOLD}${DGN}Hostname: ${BGN}$VM_HN${CL}"
  else
    exit_script
  fi

  if CPU_TYPE1=$(whiptail --backtitle "Proxmox VE Helper Scripts" --title "CPU MODEL" --radiolist "Choose" --cancel-button Exit-Script 10 58 2 \
    "0" "KVM64 (Default)" ON \
    "1" "Host" OFF \
    3>&1 1>&2 2>&3); then
    if [ "$CPU_TYPE1" = "1" ]; then
      echo -e "${OS}${BOLD}${DGN}CPU Model: ${BGN}Host${CL}"
      VM_CPU="host"
    else
      echo -e "${OS}${BOLD}${DGN}CPU Model: ${BGN}KVM64${CL}"
      VM_CPU="kvm64"
    fi
  else
    exit_script
  fi

  if VM_CORE_COUNT=$(whiptail --backtitle "Proxmox VE Helper Scripts" --inputbox "Allocate CPU Cores" 8 58 "$var_cpu" --title "CORE COUNT" --cancel-button Exit-Script 3>&1 1>&2 2>&3); then
    if [ -z "$VM_CORE_COUNT" ]; then
      VM_CORE_COUNT="$var_cpu"
    fi
    echo -e "${CPUCORE}${BOLD}${DGN}CPU Cores: ${BGN}$VM_CORE_COUNT${CL}"
  else
    exit_script
  fi

  if VM_RAM_SIZE=$(whiptail --backtitle "Proxmox VE Helper Scripts" --inputbox "Allocate RAM in MiB" 8 58 "$var_ram" --title "RAM" --cancel-button Exit-Script 3>&1 1>&2 2>&3); then
    if [ -z "$VM_RAM_SIZE" ]; then
      VM_RAM_SIZE="$var_ram"
    fi
    echo -e "${RAMSIZE}${BOLD}${DGN}RAM Size: ${BGN}$VM_RAM_SIZE${CL}"
  else
    exit_script
  fi

  if VM_BRG=$(whiptail --backtitle "Proxmox VE Helper Scripts" --inputbox "Set a LAN Bridge" 8 58 vmbr0 --title "LAN BRIDGE" --cancel-button Exit-Script 3>&1 1>&2 2>&3); then
    if [ -z "$VM_BRG" ]; then
      VM_BRG="vmbr0"
    fi
    echo -e "${BRIDGE}${BOLD}${DGN}LAN Bridge: ${BGN}$VM_BRG${CL}"
  else
    exit_script
  fi

  if VM_WAN_BRG=$(whiptail --backtitle "Proxmox VE Helper Scripts" --inputbox "Set a WAN Bridge" 8 58 "$var_wan_bridge" --title "WAN BRIDGE" --cancel-button Exit-Script 3>&1 1>&2 2>&3); then
    if [ -z "$VM_WAN_BRG" ]; then
      VM_WAN_BRG="$var_wan_bridge"
    fi
    echo -e "${BRIDGE}${BOLD}${DGN}WAN Bridge: ${BGN}$VM_WAN_BRG${CL}"
  else
    exit_script
  fi

  if MAC1=$(whiptail --backtitle "Proxmox VE Helper Scripts" --inputbox "Set a VM_MAC Address" 8 58 --title "VM_MAC ADDRESS" --cancel-button Exit-Script 3>&1 1>&2 2>&3); then
    if [ -z "$MAC1" ]; then
      VM_MAC=""
      echo -e "${MACADDRESS}${BOLD}${DGN}VM_MAC Address: ${BGN}Auto-generated${CL}"
    else
      VM_MAC="$MAC1"
      echo -e "${MACADDRESS}${BOLD}${DGN}VM_MAC Address: ${BGN}$MAC1${CL}"
    fi
  else
    exit_script
  fi

  if (whiptail --backtitle "Proxmox VE Helper Scripts" --title "START VIRTUAL VM_MACHINE" --defaultno --yesno "Start VM when completed?" 10 58); then
    VM_START="yes"
  else
    VM_START="no"
  fi

  if (whiptail --backtitle "Proxmox VE Helper Scripts" --title "ADVANCED SETTINGS COMPLETE" --yesno "Ready to create OPNsense VM?" --no-button Do-Over 10 58); then
    echo -e "${CREATING}${BOLD}${DGN}Creating a OPNsense VM using the above advanced settings${CL}"
  else
    header_info
    echo -e "${ADVANCED}${BOLD}${RD}Using Advanced Settings${CL}"
    vm_advanced_settings
  fi
}

function vm_start_script() {
  if (whiptail --backtitle "Proxmox VE Helper Scripts" --title "SETTINGS" --yesno "Use Default Settings?" --no-button Advanced 10 58); then
    header_info
    echo -e "${DEFAULT}${BOLD}${BL}Using Default Settings${CL}"
    vm_default_settings
  else
    header_info
    echo -e "${ADVANCED}${BOLD}${RD}Using Advanced Settings${CL}"
    vm_advanced_settings
  fi
}

function pre_build_script() {
  header_info
  echo -e "\n Loading..."

  if whiptail --backtitle "Proxmox VE Helper Scripts" --title "OPNsense VM" --yesno "This will create a New OPNsense VM. Proceed?" 10 58; then
    :
  else
    header_info && exit_script
  fi

  vm_starting_settings
  vm_start_script || return $?

  VM_CLOUD_INIT="${VM_CLOUD_INIT:-no}"
}

function post_install_script() {
  msg_ok "Created a OPNsense VM ${CL}${BL}(${VM_HN})"
  msg_ok "Completed successfully!\n"
  echo -e "${INFO}${YW}OPNsense runs a DHCP server on LAN (${VM_BRG}, 192.168.1.1) from its first boot, even before it is installed.${CL}"
  echo -e "${TAB}Do not start it while another DHCP server serves that bridge."
  echo -e "${INFO}${YW}OPNsense still has to be installed. Finish in the VM's Console:${CL}"
  echo -e "${TAB}1. Start the VM if it is not running and log in as ${BGN}installer${CL} with the password ${BGN}opnsense${CL}"
  echo -e "${TAB}2. Install to the first, empty disk (da0, ${VM_DISK_SIZE}). The second disk is the installer"
  echo -e "${TAB}3. Let it reboot. The installer starts again until you remove its disk on the Proxmox VE host:"
  echo -e "${TAB}   qm stop ${VM_VMID} && qm disk unlink ${VM_VMID} --idlist scsi1 --force && qm start ${VM_VMID}"
  echo -e "${TAB}4. Log in as ${BGN}root${CL} with the password ${BGN}opnsense${CL}, or the one you set in the installer"
  echo -e "${TAB}5. To start OPNsense together with the host: qm set ${VM_VMID} --onboot 1"
  echo -e "${INFO}${YW}Then open ${BGN}https://192.168.1.1${CL}${YW} from a machine on LAN${CL}"
}

# framework bootstrap
# shellcheck disable=SC1090
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/vm")
