#!/usr/bin/env bash
# Runs one group of VM installers from this checkout on the Proxmox VE host it is
# started on, and checks the VMs they make.
#
#     tests/vm-installs/installers.sh <debian|linux|appliances|turnkey> <evidence-dir>
#
# Only for the throwaway guest that tests/vm-installs/proxmox.sh starts: it takes the
# empty disk "vmdata" for an LVM-thin storage and destroys the VMs it made.
#
# Only the menus are answered by a stand-in for whiptail. qm, pvesm, pvesh and all
# downloads are the real ones.
set -Eeuo pipefail

ROOT=$(realpath "$(dirname "${BASH_SOURCE[0]}")/../..")
export REPO_BASE=http://127.0.0.1:8000
MIB=$((1024 * 1024))
CURRENT=setup
VMID=''
LAST_READ=''

# What each installer makes when every menu is accepted as offered:
# script|name|BIOS|machine|CPU|cores|memory|disk|media|cloud-init|status
declare -A DEFAULTS=()
while IFS='|' read -r script settings; do DEFAULTS[$script]=$settings; done << 'TABLE'
archlinux-vm|archlinux|ovmf|pc|kvm64|1|1024|4|disk|yes|running
debian-vm|debian|ovmf|pc|kvm64|2|2048|8|disk|yes|running
docker-vm|docker|ovmf|q35|host|2|4096|10|disk|yes|running
haos-vm|haos|ovmf|pc|kvm64|2|4096|32|disk|no|running
nextcloud-vm|turnkey-nextcloud-vm|seabios|pc|kvm64|2|2048|12|installer|no|stopped
opnsense-vm|opnsense|seabios|pc|kvm64|4|8192|10|installer|no|stopped
owncloud-vm|owncloud|seabios|pc|kvm64|2|2048|12|installer|no|stopped
proxmox-ve-vm|pve|ovmf|pc|host|4|4096|30|disk|yes|running
turnkey|turnkey|seabios|pc|kvm64|2|2048|8|installer|no|stopped
ubuntu2204-vm|ubuntu|ovmf|pc|kvm64|2|2048|5|disk|yes|running
ubuntu2404-vm|ubuntu|ovmf|pc|kvm64|2|2048|7|disk|yes|running
TABLE

step() {
  printf '\n=== %s\n' "$*"
}

fail() {
  printf '::error title=%s::%s\n' "$CURRENT" "$*"
  exit 1
}

# expect <what> <expected> <actual>
expect() {
  [[ "$3" == "$2" ]] || fail "$1 is '$3', expected '$2'"
  printf 'ok: %s is %s\n' "$1" "$2"
}

# wait_for <what> <seconds> <command...>: the limit only ends a run that hangs.
wait_for() {
  local what=$1 deadline=$((SECONDS + $2))
  shift 2
  until "$@" > /dev/null 2> "$EVIDENCE/last-error.log"; do
    if ((SECONDS >= deadline)); then
      cat "$EVIDENCE/last-error.log"
      fail "Gave up waiting until $what"
    fi
    sleep 3
  done
  printf 'ok: %s\n' "$what"
}

# ==============================================================================
# The host
# ==============================================================================

stub() {
  cat > "$STUBS/$1"
  chmod +x "$STUBS/$1"
}

# Replies by dialog title from ANSWERS, one "title=reply" line per time the dialog is
# shown; the last one repeats. Every other dialog is accepted as offered.
stub_whiptail() {
  stub whiptail << 'STUB'
#!/usr/bin/env bash
title='' kind='' default_no=0
words=() replies=() offered=()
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
shown=$(grep -cFx -- "$title" "$DIALOGS") || true
printf '%s\n' "$title" >> "$DIALOGS"
while IFS= read -r line; do
  [[ "$line" != "$title="* ]] || replies+=("${line#*=}")
done <<< "$ANSWERS"

# After the text come height and width, then the list height or the text to edit.
case "$kind" in
  yesno) answer=$( ((default_no)) && echo no || echo yes) ;;
  msgbox) exit 0 ;;
  inputbox) answer=${words[3]-} ;;
  menu)
    for ((i = 4; i < ${#words[@]}; i += 2)); do offered+=("${words[i]}"); done
    answer=${offered[0]}
    ;;
  radiolist)
    for ((i = 4; i < ${#words[@]}; i += 3)); do
      offered+=("${words[i]}")
      [[ "${words[i + 2]}" != ON ]] || answer=${words[i]}
    done
    ;;
  *)
    echo "This stand-in has no dialog '$kind'" | tee -a "$DIALOGS" >&2
    exit 255
    ;;
esac
if ((${#replies[@]})); then
  answer=${replies[shown < ${#replies[@]} ? shown : ${#replies[@]} - 1]}
fi
[[ "$kind" != yesno ]] || exit "$([[ "$answer" == yes ]] && echo 0 || echo 1)"
if ((${#offered[@]})) && ! printf '%s\n' "${offered[@]}" | grep -qFx -- "$answer"; then
  echo "'$title' does not offer '$answer'" | tee -a "$DIALOGS" >&2
  exit 255
fi
printf '%s' "$answer" >&2
STUB
}

# This guest is a VM in a VM in a VM, where KVM can be missing or be broken. A whole
# Linux kernel has to start with it before the installers may depend on it.
nested_kvm_works() {
  local cpu
  [[ -c /dev/kvm ]] || return 1
  for cpu in kvm64 host; do
    timeout 120 kvm -accel kvm -cpu "$cpu" -smp 2 -m 1024 -nographic -no-reboot -nic none \
      -kernel "/boot/vmlinuz-$(uname -r)" -append 'console=ttyS0 panic=-1' \
      < /dev/null > "$EVIDENCE/nested-kvm-$cpu.log" 2>&1 || true
    # It has no disk, so this is as far as a healthy start gets.
    grep -qa 'Unable to mount root fs' "$EVIDENCE/nested-kvm-$cpu.log" || return 1
  done
}

# Without KVM Proxmox VE refuses to start a VM that does not say so. The real qm then
# gets that one setting added, and the CPU model "host", which needs KVM, replaced.
stub_qm_without_kvm() {
  stub qm << 'STUB'
#!/usr/bin/env bash
arguments=()
for argument in "$@"; do
  [[ "$argument" != host ]] || argument=max
  arguments+=("$argument")
done
[[ "$1" != create ]] || arguments+=(--kvm 0)
exec /usr/sbin/qm "${arguments[@]}"
STUB
}

prepare_host() {
  local storage
  step 'Prepare the host'
  pveversion
  STUBS=$(mktemp -d /var/tmp/stubs.XXXXXX)
  export DIALOGS=$EVIDENCE/dialogs.log ANSWERS=''
  stub_whiptail

  # Proxmox VE has the directory storage "local" from the start.
  vgcreate -q vmdata /dev/disk/by-id/virtio-vmdata
  lvcreate -q -y --type thin-pool -L 90G -n data vmdata
  pvesm add lvmthin local-lvm --vgname vmdata --thinpool data --content images,rootdir
  pvesm status --content images | tee "$EVIDENCE/storages.log"
  for storage in local local-lvm; do
    grep -qE "^$storage +[a-z]+ +active" "$EVIDENCE/storages.log" || fail "The storage '$storage' is not active"
  done

  KVM=no
  if nested_kvm_works; then
    KVM=yes
  else
    stub_qm_without_kvm
    echo '::notice title=VM installs::No usable KVM inside the Proxmox VE guest: its VMs are emulated'
  fi
  printf 'Nested KVM: %s\n' "$KVM"

  python3 -m http.server 8000 --bind 127.0.0.1 --directory "$ROOT" > "$EVIDENCE/file-server.log" 2>&1 &
  SERVER_PID=$!
  wait_for 'the file server answers' 60 curl -fsS -o /dev/null "$REPO_BASE/misc/vm.func"
}

# ==============================================================================
# Installers
# ==============================================================================

# run_installer <script> <storage> ["dialog title=reply" ...]
# The command from the website. Sets STATUS, OUTPUT and VMID.
run_installer() {
  local script=$1 storage=$2 log
  shift 2
  log=$EVIDENCE/$CURRENT.log
  STATUS=0
  : > "$DIALOGS"
  PATH="$STUBS:$PATH" ANSWERS=$(printf '%s\n' "Storage Pools=$storage" "$@") \
    bash -c "$(curl -fsSL "$REPO_BASE/scripts/vm/$script.sh")" < /dev/null > "$log" 2>&1 || STATUS=$?
  sed -i -E 's/\x1b\[[0-9;?]*[a-zA-Z]//g; s/\r/\n/g' "$log"
  cp "$DIALOGS" "$EVIDENCE/$CURRENT-dialogs.log"
  OUTPUT=$(grep -vE '^[#=O -]*[0-9. ]*%?$' "$log") || true
  printf '%s\n' "$OUTPUT"
  VMID=$(sed -nE 's/.*Created VM ([0-9]+)$/\1/p' <<< "$OUTPUT")
}

expect_output() {
  [[ "$OUTPUT" == *"$1"* ]] || fail "The installer did not say: $1"
  printf 'ok: it said: %s\n' "$1"
}

expect_no_staging() {
  expect 'the download left behind' '' "$(find /var/tmp /opt /tmp -maxdepth 1 -name 'vm-image.*')"
}

# setting <name>: one line of the VM's configuration.
setting() {
  sed -n "s/^$1: //p" <<< "$CONFIG"
}

# option <setting> <name>: one of the comma-separated parts of a setting.
option() {
  setting "$1" | tr ',' '\n' | sed -n "s/^$2=//p"
}

volume() {
  setting "$1" | cut -d , -f 1
}

# The last two bytes of the first sector: 55aa on anything a BIOS can start, and on
# every GPT disk.
boot_signature() {
  dd if="$(pvesm path "$1")" bs=1 skip=510 count=2 status=none | od -An -tx1 | tr -d ' \n'
}

# check_volume <drive> <storage> [bytes]: Proxmox VE lists the volume on that storage.
check_volume() {
  local volid format size
  volid=$(volume "$1")
  [[ "$volid" == "$2:"* ]] || fail "$1 is '$volid', expected it on $2"
  read -r format size <<< "$(pvesm list "$2" --vmid "$VMID" | awk -v volid="$volid" '$1 == volid { print $2, $4 }')"
  expect "the format of $volid" raw "$format"
  if [[ -n "${3-}" ]]; then expect "the size of $volid" "$3" "$size"; fi
}

# check_vm <storage> <"name|BIOS|..." as in DEFAULTS>
check_vm() {
  local storage=$1 name bios machine cpu cores memory disk media cloud_init status drives=scsi0 boot=scsi0
  IFS='|' read -r name bios machine cpu cores memory disk media cloud_init status <<< "$2"
  if [[ "$KVM" == no && "$cpu" == host ]]; then cpu=max; fi

  expect 'the exit status' 0 "$STATUS"
  expect_output 'Completed successfully!'
  [[ -n "$VMID" ]] || fail 'The installer did not say which VM it created'
  expect_no_staging
  CONFIG=$(qm config "$VMID")
  printf '%s\n' "$CONFIG" | tee "$EVIDENCE/$CURRENT-config.log"

  expect 'name' "$name" "$(setting name)"
  expect 'bios' "$bios" "$(setting bios)"
  expect 'machine' "$machine" "$(setting machine)"
  expect 'cpu' "$cpu" "$(setting cpu)"
  expect 'cores' "$cores" "$(setting cores)"
  expect 'memory' "$memory" "$(setting memory)"
  expect 'qm status' "status: $status" "$(qm status "$VMID")"

  if [[ "$media" == installer ]]; then
    drives='scsi0 scsi1' boot='scsi1;scsi0'
    check_volume scsi1 "$storage"
    expect 'the boot signature of scsi1' 55aa "$(boot_signature "$(volume scsi1)")"
    expect 'the boot signature of the empty scsi0' 0000 "$(boot_signature "$(volume scsi0)")"
  else
    expect 'the boot signature of scsi0' 55aa "$(boot_signature "$(volume scsi0)")"
  fi
  if [[ "$cloud_init" == yes ]]; then
    drives="$drives scsi2"
    expect 'the cloud-init drive' "$storage" "$(volume scsi2 | sed -nE "s/^([^:]+):.*vm-$VMID-cloudinit.*/\1/p")"
    expect 'ciuser' root "$(setting ciuser)"
    expect 'ipconfig0' ip=dhcp "$(setting ipconfig0)"
  fi
  if [[ "$bios" == ovmf ]]; then
    drives="efidisk0 $drives"
    check_volume efidisk0 "$storage"
    expect 'efitype' 4m "$(option efidisk0 efitype)"
  fi
  expect 'the list of drives' "$drives" \
    "$(grep -oE '^(efidisk|ide|sata|scsi|tpmstate|unused|virtio)[0-9]+' <<< "$CONFIG" | paste -sd ' ')"
  expect 'boot' "order=$boot" "$(setting boot)"
  check_volume scsi0 "$storage" $((disk * 1024 * MIB))
  expect 'the size in the scsi0 setting' "${disk}G" "$(option scsi0 size)"
}

# check_network <net0 VLAN> <net0 MTU> <net1 bridge> <onboot>
check_network() {
  expect 'the bridge of net0' vmbr0 "$(option net0 bridge)"
  expect 'the VLAN of net0' "$1" "$(option net0 tag)"
  expect 'the MTU of net0' "$2" "$(option net0 mtu)"
  expect 'the bridge of net1' "$3" "$(option net1 bridge)"
  expect 'onboot' "$4" "$(setting onboot)"
}

remove_vm() {
  if [[ "$(qm status "$VMID")" != 'status: stopped' ]]; then qm stop "$VMID"; fi
  qm destroy "$VMID" --purge
  VMID=''
  # Gives the space back to the runner's disk.
  fstrim /
}

# install_default <script> <storage> ["dialog title=reply" ...]
install_default() {
  local wan='' onboot=1
  CURRENT=$1
  step "$1 on $2 with its default settings"
  run_installer "$@"
  check_vm "$2" "${DEFAULTS[$1]}"
  # OPNsense serves DHCP as soon as it runs, so a host reboot must not start it.
  if [[ "$1" == opnsense-vm ]]; then wan=vmbr1 onboot=0; fi
  check_network '' '' "$wan" "$onboot"
}

# ==============================================================================
# Boot proofs
# ==============================================================================

# Generous limits: without KVM a start takes many times longer.
boot_limit() {
  if [[ "$KVM" == yes ]]; then echo 900; else echo 2700; fi
}

# screen_text <vmid>: the text on the VM's screen; keeps the picture as well. It is read
# with inverted colors too, since consoles mix light and dark backgrounds.
screen_text() {
  local screen=$EVIDENCE/$CURRENT-screen invert
  pvesh create "/nodes/$(hostname)/qemu/$1/monitor" --command "screendump $screen.ppm" > /dev/null
  for invert in -negate ''; do
    magick "$screen.ppm" -colorspace Gray -resize 300% ${invert:+"$invert"} "$screen.png"
    tesseract "$screen.png" stdout --psm 6 2> /dev/null
  done
  rm -f "$screen.ppm"
}

# check_login <script>. A cloud image: it starts, has its name, an address and the whole
# disk, and the password the installer printed opens it.
check_login() {
  local password facts name disk
  IFS='|' read -r name _ _ _ _ _ disk _ <<< "${DEFAULTS[$1]}"
  password=$(sed -nE 's/.*Console login: root, password: ([^ ]+)$/\1/p' <<< "$OUTPUT")
  [[ -n "$password" ]] || fail 'The installer did not print the root password'
  facts=$(python3 "$ROOT/tests/vm-installs/serial-login.py" "/var/run/qemu-server/$VMID.serial0" "$password" \
    'ip -4 route get 10.0.2.2; lsblk -bdno SIZE /dev/sda; uname -n' "$(boot_limit)" "$EVIDENCE/$CURRENT-serial.log") ||
    fail 'root cannot log in with the printed password'
  printf 'Inside the VM:\n%s\n' "$facts"
  grep -qE ' src 10\.0\.2\.[0-9]+' <<< "$facts" || fail 'The VM has no address from DHCP'
  grep -qx $((disk * 1024 * MIB)) <<< "$facts" || fail "The VM does not see a disk of ${disk}G"
  grep -qx "$name" <<< "$facts" || fail "The VM is not called $name"
  printf 'ok: root logged in to %s with the printed password\n' "$name"
}

# Runs the command the installer printed for the end of the installation.
check_installer_removal() {
  local command
  command=$(grep -oE 'qm stop [0-9]+ && qm disk unlink .*' <<< "$OUTPUT") ||
    fail 'The installer did not say how to remove its disk'
  PATH="$STUBS:$PATH" bash -c "$command"
  CONFIG=$(qm config "$VMID")
  expect 'boot after the installation' order=scsi0 "$(setting boot)"
  expect 'the installer disk after the installation' '' "$(grep -E '^(scsi1|unused[0-9]+):' <<< "$CONFIG")"
  expect 'qm status after the installation' 'status: running' "$(qm status "$VMID")"
}

read_from_installer_disk() {
  pvesh get "/nodes/$(hostname)/qemu/$VMID/status/current" --output-format json |
    python3 -c 'import json, sys; print(json.load(sys.stdin)["blockstat"]["scsi1"]["rd_bytes"])'
}

# Its first question is how to partition the disk. Neither the boot menu nor the
# messages of the starting kernel use these words.
turnkey_installer_shown() {
  local read text
  read=$(read_from_installer_disk)
  # The boot menu is about 1 MiB, the kernel more than 8. The menu starts the installer
  # after 30 seconds. Enter does the same, in case its countdown does not run. Once the
  # kernel is read, Enter would answer the installer.
  if ((read < 8 * MIB)); then
    if [[ "$read" == "$LAST_READ" ]]; then qm sendkey "$VMID" ret; fi
    LAST_READ=$read
    return 1
  fi
  text=$(screen_text "$VMID")
  grep -iE 'partitioning|scheme|guided' <<< "$text"
}

opnsense_answers() {
  local page
  page=$(curl -ksSL --max-time 20 https://192.168.1.1/)
  grep -i opnsense <<< "$page"
}

haos_answers() {
  local address
  address=$(qm guest cmd "$VMID" network-get-interfaces | grep -m 1 -oE '10\.0\.2\.[0-9]+')
  curl -fsSL --max-time 20 -o /dev/null "http://$address:8123/"
}

# ==============================================================================
# Groups
# ==============================================================================

vm_ids() {
  qm list | awk 'NR > 1 { print $1 }' | paste -sd ' '
}

# The Debian image is 3 GiB.
check_small_disk() {
  CURRENT=small-disk
  step 'A disk smaller than the image is refused before there is a VM'
  var_disk=2 run_installer debian-vm local-lvm
  expect 'the exit status' 65 "$STATUS"
  expect_output 'Disk size 2G is too small: the image needs 3G'
  expect_no_staging
  expect 'the list of VMs' '' "$(vm_ids)"
  expect 'the list of volumes' '' "$(pvesm list local-lvm | awk 'NR > 1 { print $1 }')"
}

check_advanced_settings() {
  CURRENT=debian-advanced
  step 'debian-vm on local with advanced settings, after an ID that is in use'
  qm create 150 --name occupied
  run_installer debian-vm local 'SETTINGS=no' 'VIRTUAL VM_MACHINE ID=150' 'VIRTUAL VM_MACHINE ID=205' \
    'VM_MACHINE TYPE=q35' 'DISK SIZE=12' 'DISK CACHE=1' 'HOSTNAME=advanced' 'CPU MODEL=1' 'CORE COUNT=1' \
    'RAM=1024' 'VM_MAC ADDRESS=02:00:00:00:02:05' 'VM_VLAN=30' 'VM_MTU SIZE=1400'
  expect_output 'ID 150 is already in use'
  check_vm local 'advanced|ovmf|q35|host|1|1024|12|disk|yes|running'
  check_network 30 1400 '' 1
  expect 'the VM ID' 205 "$VMID"
  expect 'the cache of scsi0' writethrough "$(option scsi0 cache)"
  expect 'the MAC address' 02:00:00:00:02:05 "$(option net0 virtio)"
  [[ -e /sys/class/net/vmbr0v30/brif/tap205i0 ]] || fail 'The running VM is not on VLAN 30'
  [[ "$(qm showcmd 205)" == *host_mtu=1400* ]] || fail 'The running VM does not get the MTU'
  expect 'the VM that had the ID' occupied "$(qm config 150 | sed -n 's/^name: //p')"
  remove_vm
  qm destroy 150
}

# Proxmox VE's own Perl modules are all this suite needs from its prepared guest.
check_nvidia() {
  CURRENT=nvidia-integration
  step 'NVIDIA passthrough through the configuration code of Proxmox VE'
  mkdir -p /run/lock/lxc
  TMPDIR=/var/tmp python3 -B "$ROOT/tests/lib/nvidia_integration_fixture.py" "$ROOT" \
    > "$EVIDENCE/nvidia.log" 2>&1 || {
    grep -v '^PASS' "$EVIDENCE/nvidia.log" || true
    echo 'What the tools said, by number of cases:'
    grep -hoE '"stderr": ".+"' /var/tmp/nvidia-integration.*/*.json | cut -c 1-300 | sort | uniq -c | sort -rn | head -n 30 || true
    fail 'The NVIDIA integration suite failed'
  }
  tail -n 1 "$EVIDENCE/nvidia.log"
}

group_debian() {
  check_small_disk
  install_default debian-vm local-lvm
  check_login debian-vm
  remove_vm
  check_advanced_settings
  check_nvidia
}

group_linux() {
  local script storage=local
  for script in archlinux-vm ubuntu2204-vm ubuntu2404-vm docker-vm proxmox-ve-vm; do
    # By turns, so that both kinds of storage are used.
    if [[ "$storage" == local ]]; then storage=local-lvm; else storage=local; fi
    install_default "$script" "$storage"
    check_login "$script"
    remove_vm
  done
}

group_appliances() {
  install_default haos-vm local
  # Too slow to be worth waiting for without KVM.
  if [[ "$KVM" == yes ]]; then
    wait_for 'Home Assistant answers on port 8123' 1200 haos_answers
  fi
  remove_vm

  install_default opnsense-vm local-lvm
  # scsi0 is empty, so an answer on LAN can only come from the system on scsi1.
  ip address add 192.168.1.2/24 dev vmbr0
  qm start "$VMID"
  wait_for 'the OPNsense installer image runs from scsi1' "$(boot_limit)" opnsense_answers
  check_installer_removal
  remove_vm
}

group_turnkey() {
  install_default nextcloud-vm local
  remove_vm
  install_default owncloud-vm local-lvm
  remove_vm
  # The smallest appliance.
  install_default turnkey local 'TURNKEY APPLIANCE=core'
  qm start "$VMID"
  wait_for 'the TurnKey installer runs from scsi1' "$(boot_limit)" turnkey_installer_shown
  check_installer_removal
  remove_vm
}

# ==============================================================================

collect_evidence() {
  qm list > "$EVIDENCE/vms.log"
  df -h > "$EVIDENCE/space.log"
  lvs >> "$EVIDENCE/space.log"
  if [[ -n "$VMID" && "$(qm status "$VMID")" == 'status: running' ]]; then
    qm status "$VMID" --verbose > "$EVIDENCE/$CURRENT-status.log"
    screen_text "$VMID" > "$EVIDENCE/$CURRENT-screen.txt"
    printf '::group::The screen of the VM\n'
    cat "$EVIDENCE/$CURRENT-screen.txt"
    printf '::endgroup::\n'
  fi
}

finish() {
  local status=$?
  trap - EXIT ERR
  set +e
  if ((status != 0)); then collect_evidence 2> "$EVIDENCE/collect-errors.log"; fi
  [[ -z "${SERVER_PID:-}" ]] || kill "$SERVER_PID"
  exit "$status"
}

main() {
  if [[ $# != 2 ]] || ! declare -F "group_$1" > /dev/null; then
    printf 'usage: %s <debian|linux|appliances|turnkey> <evidence-dir>\n' "$0" >&2
    exit 64
  fi
  [[ -b /dev/disk/by-id/virtio-vmdata ]] || {
    printf 'This needs the guest that tests/vm-installs/proxmox.sh starts.\n' >&2
    exit 77
  }
  EVIDENCE=$2
  mkdir -p "$EVIDENCE"
  trap finish EXIT
  trap 'printf "Failed at line %s: %s\n" "$LINENO" "$BASH_COMMAND" >&2' ERR
  prepare_host
  "group_$1"
  step "The $1 installers passed"
}

main "$@"
