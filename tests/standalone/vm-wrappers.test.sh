#!/usr/bin/env bash
# Runs the real menus of every VM wrapper and checks the settings handed to the framework.
set -euo pipefail

ROOT=$(realpath "$(dirname "${BASH_SOURCE[0]}")/../..")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export LC_ALL=C
# shellcheck disable=SC2086  # names of settings left in the environment
unset ${!VM_@} ${!var_@}

check() {
  if [[ "$1" == "$2" ]]; then
    printf 'PASS %s\n' "$3"
  else
    printf 'FAIL %s expected <%s>, got <%s>\n' "$3" "$2" "$1" >&2
    exit 1
  fi
}
contains() { check "$(grep -cF -- "$2" "$1" > "$work/count" && echo yes || echo no)" yes "$3"; }
lacks() { check "$(grep -cF -- "$2" "$1" > "$work/count" && echo yes || echo no)" no "$3"; }

# Display helpers the framework defines before pre_build_script runs.
for name in CONTAINERID CONTAINERTYPE DISKSIZE HOSTNAME OS CPUCORE RAMSIZE BRIDGE MACADDRESS VLANTAG DEFAULT GATEWAY \
  CREATING ADVANCED CROSS INFO TAB BOLD DGN BGN CL BL RD YW; do printf -v "$name" ''; done
terminal_clear() { :; }
msg_ok() { printf '%s\n' "$*"; }
msg_error() { printf '%s\n' "$*" >&2; }
exit_script() {
  : > "$work/cancelled"
  exit 0
}
sleep() { :; }
dpkg() { echo amd64; }

next_id=105
get_valid_nextid() {
  [[ "$next_id" != fail ]] || return 3
  echo "$next_id"
}
vm_id_available() {
  case "$1" in
    100) return 1 ;;
    abc) return 65 ;;
  esac
}

network=up
curl() {
  [[ "$network" == up ]] || return 22
  case "${!#}" in
    https://version.home-assistant.io/stable.json) cat "$work/stable.json" ;;
    https://mirror.turnkeylinux.org/turnkeylinux/images/iso/) cat "$work/index.html" ;;
    *) return 22 ;;
  esac
}

# Replies by dialog title: one line per time the dialog is shown, the last one repeats.
# Dialogs without a reply are accepted as offered. "cancel" is the cancel button.
declare -A answers=()
whiptail() {
  local title="" kind="" default_no=0 count answer i
  local -a words=() replies=()
  while (($#)); do
    case "$1" in
      --title)
        title=$2
        shift
        ;;
      --backtitle | --cancel-button | --no-button) shift ;;
      --defaultno) default_no=1 ;;
      --*) kind=${1#--} ;;
      *) words+=("$1") ;;
    esac
    shift
  done
  [[ "${words[0]}" != *Proceed\?* ]] || title=PROCEED
  count=$(cut -d '|' -f 1 "$work/dialogs" | grep -cFx -- "$title") || true
  printf '%s|%s\n' "$title" "${words[*]}" >> "$work/dialogs"

  answer=${answers[$title]-offered}
  mapfile -t replies <<< "$answer"
  answer=${replies[count]-${replies[-1]}}
  [[ "$answer" != cancel ]] || return 1
  if [[ "$answer" == offered ]]; then
    case "$kind" in
      yesno) return "$default_no" ;;
      inputbox) answer=${words[3]-} ;;
      menu) answer=${words[4]} ;;
      radiolist)
        for ((i = 4; i < ${#words[@]}; i += 3)); do
          [[ "${words[i + 2]}" != ON ]] || answer=${words[i]}
        done
        ;;
    esac
  fi
  case "$kind" in
    yesno) [[ "$answer" == yes ]] ;;
    msgbox) return 0 ;;
    *) printf '%s' "$answer" >&2 ;;
  esac
}

wrappers=()
for script in "$ROOT"/scripts/vm/*.sh; do
  slug=$(basename "$script" .sh)
  wrappers+=("$slug")
  check "$(tail -n 1 "$script")" 'source <(curl -fsSL "$REPO_BASE/misc/bootstrap/vm")' "$slug ends with the bootstrap"
  sed '$d' "$script" > "$work/$slug.func"
  for key in cpu ram disk; do
    check "$(sed -nE "s/^$key: *//p" "$ROOT/_vm/$slug.md")" "$(sed -nE "s/^var_$key=.*:-([0-9]+).*/\1/p" "$script")" "$slug page shows the default $key"
  done
done

export_all() {
  local setting
  for setting in "$@"; do export "${setting?}"; done
}

# run <wrapper> [NAME=value...]: pre_build_script with these variables in the environment
run() {
  local slug=$1
  shift
  rm -f "$work/settings" "$work/cancelled" "$work/url"
  : > "$work/dialogs"
  status=0
  (
    export_all "$@"
    # shellcheck source=/dev/null
    source "$work/$slug.func"
    pre_build_script > "$work/output" 2>&1 || exit $?
    for name in VMID MACHINE CPU DISK_CACHE BIOS DISK_SIZE CORE_COUNT RAM_SIZE HN BRG MAC VLAN MTU CLOUD_INIT START MEDIA WAN_BRG; do
      name=VM_$name
      printf '%s ' "${!name:--}"
    done > "$work/settings"
    printf '%s' "$VM_URL" > "$work/url"
    [[ -z "${VM_DISK_FORMAT+set}" ]] || printf 'VM_DISK_FORMAT is set' >> "$work/settings"
  ) || status=$?
}
settings() { sed 's/ $//' "$work/settings"; }
stopped() { check "$([[ -f "$work/settings" ]] && echo built || echo stopped)" stopped "$1"; }

cat > "$work/stable.json" << 'JSON'
{
  "channel": "stable",
  "homeassistant": {
    "default": "2026.12.3"
  },
  "hassos": {
    "ova": "18.4",
    "rpi5-64": "18.5"
  }
}
JSON
{
  printf '<tr><td><a href="../">../</a></td></tr>\n'
  for file in ansible-18.0-bookworm ansible-19.1.3-trixie ansible-19.0.3-trixie core-18.0rc1-bookworm core-18.0-bookworm \
    domain-controller-19.1.1-trixie drupal10-19.0.5-trixie lamp-19.1.9-trixie lamp-19.1.10-trixie \
    nextcloud-19.0-trixie nextcloud-19.0-2-trixie nextcloud-19.0.3-trixie; do
    printf '<tr><td><a href="turnkey-%s-amd64.iso">x</a></td></tr>\n' "$file"
    printf '<tr><td><a href="turnkey-%s-amd64.iso.hash">x</a></td></tr>\n' "$file"
  done
} > "$work/index.html"

# Columns: id machine cpu cache bios disk cores ram name bridge mac vlan mtu cloud-init start media wan
declare -A defaults=(
  ["archlinux-vm"]='105 pc kvm64 none ovmf 4G 1 1024 archlinux vmbr0 - - - yes yes - -'
  ["debian-vm"]='105 pc kvm64 none ovmf 8G 2 2048 debian vmbr0 - - - yes yes - -'
  ["docker-vm"]='105 q35 host none ovmf 10G 2 4096 docker vmbr0 - - - yes yes - -'
  ["haos-vm"]='105 pc kvm64 none ovmf 32G 2 4096 haos vmbr0 - - - no yes - -'
  ["nextcloud-vm"]='105 pc kvm64 none seabios 12G 2 2048 turnkey-nextcloud-vm vmbr0 - - - no no installer -'
  ["opnsense-vm"]='105 pc kvm64 none seabios 10G 4 8192 opnsense vmbr0 - - - no no installer vmbr1'
  ["owncloud-vm"]='105 pc kvm64 none seabios 12G 2 2048 owncloud vmbr0 - - - no no installer -'
  ["proxmox-ve-vm"]='105 pc host none ovmf 30G 4 4096 pve vmbr0 - - - yes yes - -'
  ["turnkey"]='105 pc kvm64 none seabios 8G 2 2048 turnkey vmbr0 - - - no no installer -'
  ["ubuntu2204-vm"]='105 pc kvm64 none ovmf 5G 2 2048 ubuntu vmbr0 - - - yes yes - -'
  ["ubuntu2404-vm"]='105 pc kvm64 none ovmf 7G 2 2048 ubuntu vmbr0 - - - yes yes - -'
)
mac=AA:BB:CC:DD:EE:01
declare -A chosen=(
  ["archlinux-vm"]="200 q35 host writethrough ovmf 40G 6 6000 mybox vmbr7 $mac 30 9000 yes no - -"
  ["debian-vm"]="200 q35 host writethrough ovmf 40G 6 6000 mybox vmbr7 $mac 30 9000 yes no - -"
  ["docker-vm"]="200 pc kvm64 writethrough ovmf 40G 6 6000 mybox vmbr7 $mac 30 9000 yes no - -"
  ["haos-vm"]="200 q35 host writethrough ovmf 40G 6 6000 mybox vmbr7 $mac 30 9000 no no - -"
  ["nextcloud-vm"]="200 q35 host writethrough seabios 12G 6 6000 mybox vmbr7 $mac 30 9000 no yes installer -"
  ["opnsense-vm"]="200 q35 host writethrough seabios 10G 6 6000 mybox vmbr7 $mac - - no yes installer vmbr8"
  ["owncloud-vm"]="200 q35 host writethrough seabios 40G 6 6000 mybox vmbr7 $mac 30 9000 no yes installer -"
  ["proxmox-ve-vm"]="200 pc host none ovmf 40G 6 6000 mybox vmbr7 $mac 30 9000 yes no - -"
  ["turnkey"]="200 q35 host writethrough seabios 40G 6 6000 mybox vmbr7 $mac 30 9000 no yes installer -"
  ["ubuntu2204-vm"]="200 q35 host writethrough ovmf 40G 6 6000 mybox vmbr7 $mac 30 9000 yes no - -"
  ["ubuntu2404-vm"]="200 q35 host writethrough ovmf 40G 6 6000 mybox vmbr7 $mac 30 9000 yes no - -"
)
turnkey_isos=https://mirror.turnkeylinux.org/turnkeylinux/images/iso
declare -A images=(
  ["archlinux-vm"]=https://geo.mirror.pkgbuild.com/images/latest/Arch-Linux-x86_64-cloudimg.qcow2
  ["debian-vm"]=https://cloud.debian.org/images/cloud/bookworm/latest/debian-12-generic-amd64.qcow2
  ["docker-vm"]=https://cloud.debian.org/images/cloud/trixie/latest/debian-13-generic-amd64.qcow2
  ["haos-vm"]=https://github.com/home-assistant/operating-system/releases/download/18.4/haos_ova-18.4.qcow2.xz
  ["nextcloud-vm"]=$turnkey_isos/turnkey-nextcloud-18.1-bookworm-amd64.iso
  ["opnsense-vm"]=https://pkg.opnsense.org/releases/26.7/OPNsense-26.7-vga-amd64.img.bz2
  ["owncloud-vm"]=$turnkey_isos/turnkey-owncloud-19.1.1-trixie-amd64.iso
  ["proxmox-ve-vm"]=https://cloud.debian.org/images/cloud/trixie/latest/debian-13-generic-amd64.qcow2
  ["turnkey"]=$turnkey_isos/turnkey-ansible-19.1.3-trixie-amd64.iso
  ["ubuntu2204-vm"]=https://cloud-images.ubuntu.com/jammy/current/jammy-server-cloudimg-amd64.img
  ["ubuntu2404-vm"]=https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img
)

for slug in "${wrappers[@]}"; do
  answers=()
  run "$slug"
  check "$status" 0 "$slug default settings succeed"
  check "$(settings)" "${defaults[$slug]}" "$slug default settings"
  check "$(cat "$work/url")" "${images[$slug]}" "$slug image"

  answers=([SETTINGS]=no)
  run "$slug"
  check "$(settings)" "${defaults[$slug]}" "$slug advanced settings start from the defaults"
  check "$(cat "$work/url")" "${images[$slug]}" "$slug image with advanced settings"
  run "$slug" var_cpu=3 var_ram=3000 var_disk=33
  check "$(settings | cut -d ' ' -f 6-8)" '33G 3 3000' "$slug advanced settings start from var_cpu, var_ram and var_disk"

  start=no
  [[ "${defaults[$slug]}" != *' no installer '* ]] || start=yes
  answers=([SETTINGS]=no ["VIRTUAL VM_MACHINE ID"]=200 ["VM_MACHINE TYPE"]=q35 ["DISK SIZE"]=40 ["DISK CACHE"]=1 [HOSTNAME]=MyBox
    ["CPU MODEL"]=1 ["CORE COUNT"]=6 [RAM]=6000 [BRIDGE]=vmbr7 ["LAN BRIDGE"]=vmbr7 ["WAN BRIDGE"]=vmbr8 ["VM_MAC ADDRESS"]=$mac
    [VM_VLAN]=30 ["VM_MTU SIZE"]=9000 ["START VIRTUAL VM_MACHINE"]=$start)
  [[ "$slug" != docker-vm ]] || answers+=(["VM_MACHINE TYPE"]=i440fx ["CPU MODEL"]=0)
  run "$slug"
  check "$(settings)" "${chosen[$slug]}" "$slug advanced settings use the answers"
  answers["ADVANCED SETTINGS COMPLETE"]=$'no\nyes'
  run "$slug"
  check "$(settings)" "${chosen[$slug]}" "$slug do-over asks again"
  check "$(grep -c '^HOSTNAME|' "$work/dialogs")" 2 "$slug do-over repeats the dialogs"

  network=down
  answers=()
  run "$slug" VM_URL=https://example.invalid/own.qcow2
  check "$(cat "$work/url")" https://example.invalid/own.qcow2 "$slug keeps an explicit VM_URL"
  answers=([SETTINGS]=no)
  run "$slug" VM_URL=https://example.invalid/own.qcow2
  check "$(cat "$work/url")" https://example.invalid/own.qcow2 "$slug keeps an explicit VM_URL with advanced settings"
  network=up

  answers=([SETTINGS]=no ["VIRTUAL VM_MACHINE ID"]=$'100\n200')
  run "$slug"
  check "$(settings | cut -d ' ' -f 1)" 200 "$slug asks again for an occupied ID"
  contains "$work/output" 'ID 100 is already in use' "$slug says the ID is occupied"
  answers["VIRTUAL VM_MACHINE ID"]=
  run "$slug"
  check "$(settings | cut -d ' ' -f 1)" 105 "$slug picks a free ID for an empty answer"
  answers["VIRTUAL VM_MACHINE ID"]=abc
  run "$slug"
  check "$status" 65 "$slug returns any other ID failure"
  stopped "$slug stops at an ID failure"

  next_id=fail
  for mode in yes no; do
    answers=([SETTINGS]=$mode)
    run "$slug"
    check "$status" 3 "$slug returns a failed ID lookup (default settings: $mode)"
    stopped "$slug stops without an ID (default settings: $mode)"
  done
  next_id=105

  for dialog in PROCEED 'VIRTUAL VM_MACHINE ID' HOSTNAME; do
    answers=([SETTINGS]=no ["$dialog"]=cancel)
    run "$slug"
    check "$([[ -f "$work/cancelled" ]] && echo yes || echo no)" yes "$slug can be cancelled at $dialog"
    stopped "$slug builds nothing after cancelling at $dialog"
  done
done

# Home Assistant OS version lookup
answers=()
for failure in down empty; do
  [[ "$failure" == empty ]] || network=down
  [[ "$failure" == down ]] || echo '{ "hassos": {} }' > "$work/stable.json"
  run haos-vm
  check "$status" 1 "haos stops when the version lookup fails ($failure)"
  contains "$work/output" 'Could not find the current Home Assistant OS version' "haos explains the failure ($failure)"
  stopped "haos builds nothing without a version ($failure)"
  network=up
done

# TurnKey appliance list
expected='ansible 19.1.3 turnkey-ansible-19.1.3-trixie-amd64.iso
core 18.0 turnkey-core-18.0-bookworm-amd64.iso
domain-controller 19.1.1 turnkey-domain-controller-19.1.1-trixie-amd64.iso
drupal10 19.0.5 turnkey-drupal10-19.0.5-trixie-amd64.iso
lamp 19.1.10 turnkey-lamp-19.1.10-trixie-amd64.iso
nextcloud 19.0.3 turnkey-nextcloud-19.0.3-trixie-amd64.iso'
check "$(
  # shellcheck source=/dev/null
  source "$work/turnkey.func"
  turnkey_newest_isos < "$work/index.html"
)" "$expected" 'turnkey finds the newest ISO of each appliance'
answers=(["TURNKEY APPLIANCE"]=domain-controller)
run turnkey
check "$(cat "$work/url")" "$turnkey_isos/turnkey-domain-controller-19.1.1-trixie-amd64.iso" 'turnkey uses the chosen appliance'
contains "$work/dialogs" 'ansible 19.1.3 core 18.0 domain-controller 19.1.1' 'turnkey offers appliances with their versions'
answers=(["TURNKEY APPLIANCE"]=cancel)
run turnkey
stopped 'turnkey builds nothing after cancelling the appliance menu'
answers=()
run turnkey VM_URL=https://example.invalid/own.iso
lacks "$work/dialogs" 'TURNKEY APPLIANCE' 'turnkey skips the list for an explicit VM_URL'
for failure in down empty; do
  [[ "$failure" == empty ]] || network=down
  [[ "$failure" == down ]] || echo '<html></html>' > "$work/index.html"
  run turnkey
  check "$status" 1 "turnkey stops without an appliance list ($failure)"
  contains "$work/output" 'Could not read the TurnKey appliance list' "turnkey explains the failure ($failure)"
  network=up
done

# Docker operating systems
debian=https://cloud.debian.org/images/cloud ubuntu=https://cloud-images.ubuntu.com
while read -r os cloud_init used image; do
  answers=(["SELECT OS"]=$os [CLOUD - INIT]=$cloud_init)
  run docker-vm
  check "$(cat "$work/url") $(settings | cut -d ' ' -f 14)" "$image $used" "docker $os with Cloud-Init $cloud_init"
done << EOF
debian13 yes yes $debian/trixie/latest/debian-13-generic-amd64.qcow2
debian13 no no $debian/trixie/latest/debian-13-nocloud-amd64.qcow2
debian12 yes yes $debian/bookworm/latest/debian-12-generic-amd64.qcow2
debian12 no no $debian/bookworm/latest/debian-12-nocloud-amd64.qcow2
ubuntu2404 no yes $ubuntu/noble/current/noble-server-cloudimg-amd64.img
ubuntu2204 no yes $ubuntu/jammy/current/jammy-server-cloudimg-amd64.img
EOF
answers=(["SELECT OS"]=cancel)
run docker-vm
stopped 'docker builds nothing after cancelling the OS menu'

# OPNsense bridges
answers=()
run opnsense-vm var_wan_bridge=vmbr5
check "$(settings | cut -d ' ' -f 10,17)" 'vmbr0 vmbr5' 'opnsense takes the WAN bridge from var_wan_bridge'
answers=([SETTINGS]=no ["WAN BRIDGE"]=cancel)
run opnsense-vm
stopped 'opnsense builds nothing after cancelling the WAN bridge'

# finish <wrapper> [NAME=value...]: the completion text
finish() {
  local slug=$1
  shift
  (
    export_all VM_VMID=105 VM_HN=box VM_BRG=vmbr0 VM_DISK_SIZE=12G "$@"
    # shellcheck source=/dev/null
    source "$work/$slug.func"
    post_install_script
  ) > "$work/output"
}
for slug in ubuntu2204-vm ubuntu2404-vm; do
  finish "$slug" VM_START=yes
  lacks "$work/output" 'before starting' "$slug does not ask for setup before a start that already happened"
  finish "$slug" VM_START=no
  contains "$work/output" 'Setup Cloud-Init before starting' "$slug asks for Cloud-Init setup when the VM is stopped"
done
finish proxmox-ve-vm
contains "$work/output" 'VM_PASSWORD' 'proxmox-ve says where the root password comes from'
contains "$work/output" 'apt install proxmox-default-kernel' 'proxmox-ve prints the kernel step'
finish docker-vm USE_CLOUD_INIT=no OS_TYPE=debian
contains "$work/output" 'log in on the console as root, no password' 'docker explains the nocloud login'
contains "$work/output" 'get.docker.com' 'docker says how to install Docker'
for slug in nextcloud-vm owncloud-vm turnkey opnsense-vm; do
  finish "$slug"
  contains "$work/output" "Finish in the VM's Console" "$slug explains the installer"
  contains "$work/output" 'qm disk unlink 105 --idlist scsi1 --force' "$slug says how to remove the installer disk"
done
contains "$work/output" 'DHCP server on LAN (vmbr0, 192.168.1.1)' 'opnsense warns about its DHCP server'
contains "$work/output" 'installer with the password opnsense' 'opnsense prints the installer login'
