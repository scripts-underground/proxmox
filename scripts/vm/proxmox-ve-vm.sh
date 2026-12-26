#!/usr/bin/env bash
# shellcheck disable=SC2034
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# shellcheck disable=SC2034
# Read by the framework - shellcheck cannot see the caller
APP="Proxmox VE (Nested)"
var_cpu="${var_cpu:-4}"
var_ram="${var_ram:-4096}"
var_disk="${var_disk:-30}"
VM_URL="${VM_URL:-https://cloud.debian.org/images/cloud/trixie/latest/debian-13-generic-amd64.qcow2}"
VM_OSTYPE="${VM_OSTYPE:-l26}"
VM_BIOS="${VM_BIOS:-ovmf}"
VM_CLOUD_INIT="${VM_CLOUD_INIT:-yes}"

function header_info {
  terminal_clear
  cat << "EOF"
    ____                      __                    _    ______    __  __
   / __ \_________  _  ______/ /___  ____     _   __| |  / / __ \  / / / /
  / /_/ / ___/ __ \| |/_/ __  / __ \/ __ \   | | / /| | / / / / / / / / /
 / ____/ /  / /_/ />  </ /_/ / /_/ / /_/ /   | |/ / | |/ / /_/ / / /_/ /
/_/   /_/   \____/_/|_|\__,_/\____/\____/    |___/  |___/\____/  \____/

EOF
}

# Default and advanced settings both start from these values.
function vm_starting_settings() {
  VM_MACHINE="pc"
  VM_DISK_SIZE="${var_disk:-30}G"
  VM_DISK_CACHE="none"
  VM_HN="pve"
  VM_CPU="host"
  VM_CORE_COUNT="${var_cpu:-4}"
  VM_RAM_SIZE="${var_ram:-4096}"
  VM_BRG="vmbr0"
  VM_MAC=""
  VM_VLAN=""
  VM_MTU=""
  VM_START="yes"
}

function vm_default_settings() {
  VM_VMID=$(get_valid_nextid) || return $?
  echo -e "${CONTAINERID}${BOLD}${DGN}Virtual Machine ID: ${BGN}${VM_VMID}${CL}"
  echo -e "${CONTAINERTYPE}${BOLD}${DGN}Machine Type: ${BGN}i440fx${CL}"
  echo -e "${DISKSIZE}${BOLD}${DGN}Disk Size: ${BGN}${VM_DISK_SIZE}${CL}"
  echo -e "${HOSTNAME}${BOLD}${DGN}Hostname: ${BGN}${VM_HN}${CL}"
  echo -e "${OS}${BOLD}${DGN}CPU Model: ${BGN}Host (nested virt)${CL}"
  echo -e "${CPUCORE}${BOLD}${DGN}CPU Cores: ${BGN}${VM_CORE_COUNT}${CL}"
  echo -e "${RAMSIZE}${BOLD}${DGN}RAM Size: ${BGN}${VM_RAM_SIZE}${CL}"
  echo -e "${BRIDGE}${BOLD}${DGN}Bridge: ${BGN}${VM_BRG}${CL}"
  echo -e "${MACADDRESS}${BOLD}${DGN}VM_MAC Address: ${BGN}Auto-generated${CL}"
  echo -e "${VLANTAG}${BOLD}${DGN}VM_VLAN: ${BGN}Default${CL}"
  echo -e "${DEFAULT}${BOLD}${DGN}Interface VM_MTU Size: ${BGN}Default${CL}"
  echo -e "${GATEWAY}${BOLD}${DGN}Start VM when completed: ${BGN}yes${CL}"
  echo -e "${CREATING}${BOLD}${DGN}Creating a Proxmox VE (Nested) VM using the above default settings${CL}"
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

  if VM_DISK_SIZE=$(whiptail --backtitle "Proxmox VE Helper Scripts" --inputbox "Set Disk Size in GiB" 8 58 "$var_disk" --title "DISK SIZE" --cancel-button Exit-Script 3>&1 1>&2 2>&3); then
    VM_DISK_SIZE=$(echo "$VM_DISK_SIZE" | tr -d ' ')
    if [[ "$VM_DISK_SIZE" =~ ^[0-9]+$ ]]; then
      VM_DISK_SIZE="${VM_DISK_SIZE}G"
      echo -e "${DISKSIZE}${BOLD}${DGN}Disk Size: ${BGN}$VM_DISK_SIZE${CL}"
    elif [[ "$VM_DISK_SIZE" =~ ^[0-9]+G$ ]]; then
      echo -e "${DISKSIZE}${BOLD}${DGN}Disk Size: ${BGN}$VM_DISK_SIZE${CL}"
    else
      echo -e "${DISKSIZE}${BOLD}${RD}Invalid Disk Size.${CL}"
      exit_script
    fi
  else
    exit_script
  fi

  if VM_NAME=$(whiptail --backtitle "Proxmox VE Helper Scripts" --inputbox "Set Hostname" 8 58 "pve" --title "HOSTNAME" --cancel-button Exit-Script 3>&1 1>&2 2>&3); then
    VM_HN=$(echo "${VM_NAME,,}" | tr -d ' ')
    VM_HN="${VM_HN:-pve}"
    echo -e "${HOSTNAME}${BOLD}${DGN}Hostname: ${BGN}$VM_HN${CL}"
  else
    exit_script
  fi

  if VM_CORE_COUNT=$(whiptail --backtitle "Proxmox VE Helper Scripts" --inputbox "Allocate CPU Cores" 8 58 "$var_cpu" --title "CORE COUNT" --cancel-button Exit-Script 3>&1 1>&2 2>&3); then
    VM_CORE_COUNT="${VM_CORE_COUNT:-$var_cpu}"
    echo -e "${CPUCORE}${BOLD}${DGN}CPU Cores: ${BGN}$VM_CORE_COUNT${CL}"
  else
    exit_script
  fi

  if VM_RAM_SIZE=$(whiptail --backtitle "Proxmox VE Helper Scripts" --inputbox "Allocate RAM in MiB" 8 58 "$var_ram" --title "RAM" --cancel-button Exit-Script 3>&1 1>&2 2>&3); then
    VM_RAM_SIZE="${VM_RAM_SIZE:-$var_ram}"
    echo -e "${RAMSIZE}${BOLD}${DGN}RAM Size: ${BGN}$VM_RAM_SIZE${CL}"
  else
    exit_script
  fi

  if VM_BRG=$(whiptail --backtitle "Proxmox VE Helper Scripts" --inputbox "Set a Bridge" 8 58 vmbr0 --title "BRIDGE" --cancel-button Exit-Script 3>&1 1>&2 2>&3); then
    VM_BRG="${VM_BRG:-vmbr0}"
    echo -e "${BRIDGE}${BOLD}${DGN}Bridge: ${BGN}$VM_BRG${CL}"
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

  if VLAN1=$(whiptail --backtitle "Proxmox VE Helper Scripts" --inputbox "Set a Vlan (leave blank for default)" 8 58 --title "VM_VLAN" --cancel-button Exit-Script 3>&1 1>&2 2>&3); then
    if [ -z "$VLAN1" ]; then
      VM_VLAN=""
      echo -e "${VLANTAG}${BOLD}${DGN}VM_VLAN: ${BGN}Default${CL}"
    else
      VM_VLAN="$VLAN1"
      echo -e "${VLANTAG}${BOLD}${DGN}VM_VLAN: ${BGN}$VLAN1${CL}"
    fi
  else
    exit_script
  fi

  if MTU1=$(whiptail --backtitle "Proxmox VE Helper Scripts" --inputbox "Set Interface VM_MTU Size (leave blank for default)" 8 58 --title "VM_MTU SIZE" --cancel-button Exit-Script 3>&1 1>&2 2>&3); then
    if [ -z "$MTU1" ]; then
      VM_MTU=""
      echo -e "${DEFAULT}${BOLD}${DGN}Interface VM_MTU Size: ${BGN}Default${CL}"
    else
      VM_MTU="$MTU1"
      echo -e "${DEFAULT}${BOLD}${DGN}Interface VM_MTU Size: ${BGN}$MTU1${CL}"
    fi
  else
    exit_script
  fi

  if (whiptail --backtitle "Proxmox VE Helper Scripts" --title "START VIRTUAL VM_MACHINE" --yesno "Start VM when completed?" 10 58); then
    VM_START="yes"
  else
    VM_START="no"
  fi

  if (whiptail --backtitle "Proxmox VE Helper Scripts" --title "ADVANCED SETTINGS COMPLETE" --yesno "Ready to create a Proxmox VE VM?" --no-button Do-Over 10 58); then
    echo -e "${CREATING}${BOLD}${DGN}Creating a Proxmox VE VM using the above advanced settings${CL}"
  else
    terminal_clear
    echo -e "${ADVANCED}${BOLD}${RD}Using Advanced Settings${CL}"
    vm_advanced_settings
  fi
}

function vm_start_script() {
  if (whiptail --backtitle "Proxmox VE Helper Scripts" --title "SETTINGS" --yesno "Use Default Settings?" --no-button Advanced 10 58); then
    terminal_clear
    echo -e "${DEFAULT}${BOLD}${BL}Using Default Settings${CL}"
    vm_default_settings
  else
    terminal_clear
    echo -e "${ADVANCED}${BOLD}${RD}Using Advanced Settings${CL}"
    vm_advanced_settings
  fi
}

function pre_build_script() {
  header_info
  echo -e "\n Loading..."

  if whiptail --backtitle "Proxmox VE Helper Scripts" --title "Proxmox VE (Nested)" --yesno "This will create a nested Proxmox VE virtual machine. Proceed?" 10 58; then
    :
  else
    header_info && exit_script
  fi

  vm_starting_settings
  vm_start_script || return $?

  VM_CLOUD_INIT="${VM_CLOUD_INIT:-yes}"
}

# https://pve.proxmox.com/wiki/Install_Proxmox_VE_on_Debian_13_Trixie, plus what a Cloud-Init image needs
function proxmox_install_steps() {
  cat << 'EOF'
  1. Give the VM a static IP address: VM > Cloud-Init > IP Config, then shut it down and start it again.

  2. In the VM, stop Cloud-Init from rewriting /etc/hosts, then edit that file so
     the hostname points to the static IP address instead of 127.0.1.1:

touch /etc/cloud/cloud-init.disabled
hostname --ip-address

  3. Add the Proxmox VE repository, then install and boot its kernel:

wget https://enterprise.proxmox.com/debian/proxmox-archive-keyring-trixie.gpg -O /usr/share/keyrings/proxmox-archive-keyring.gpg
cat > /etc/apt/sources.list.d/pve-install-repo.sources << EOL
Types: deb
URIs: http://download.proxmox.com/debian/pve
Suites: trixie
Components: pve-no-subscription
Signed-By: /usr/share/keyrings/proxmox-archive-keyring.gpg
EOL
apt update && apt full-upgrade
apt install proxmox-default-kernel
systemctl reboot

  4. After the reboot, install Proxmox VE and remove the Debian kernel:

apt install proxmox-ve postfix open-iscsi chrony
apt remove linux-image-amd64 'linux-image-6.12*'
update-grub

  5. Open https://<vm-ip>:8006/, log in as root (PAM) and create the bridge vmbr0 on the VM's network card.

EOF
}

function post_install_script() {
  msg_ok "Created Proxmox VE VM ${CL}${BL}(${VM_HN})"
  msg_ok "Completed successfully!\n"
  echo -e "${INFO}${YW}Debian 13 VM is ready for Proxmox VE installation.${CL}"
  echo -e "${INFO}${YW}Root password (set via Cloud-Init): your VM_PASSWORD, or the generated one shown above${CL}"
  echo -e "${INFO}${YW}Log in as root in the VM's Console and install Proxmox VE:${CL}\n"
  proxmox_install_steps
  echo -e "${INFO}${YW}Full guide: https://pve.proxmox.com/wiki/Install_Proxmox_VE_on_Debian_13_Trixie${CL}"
}

# framework bootstrap
# shellcheck disable=SC1090
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/vm")
