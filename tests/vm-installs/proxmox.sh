#!/usr/bin/env bash
# Runs the VM installers and the guest suites on a real Proxmox VE 9 that is itself a
# virtual machine.
#
#     tests/vm-installs/proxmox.sh prepare <disk-dir>
#     tests/vm-installs/proxmox.sh check <disk-dir> <evidence-dir> <group>
#     tests/vm-installs/proxmox.sh suites <disk-dir> <evidence-dir> <group>
#
# Only for a throwaway machine with /dev/kvm, such as a GitHub runner: it installs
# packages and opens /dev/kvm to every user. "prepare" makes a disk with Proxmox VE
# and the SSH keys for it. The other two start a copy of that disk. "check" runs one
# group of tests/vm-installs/installers.sh in it, "suites" one group of
# tests/guest-suites/run.sh.
set -Eeuo pipefail

ROOT=$(realpath "$(dirname "${BASH_SOURCE[0]}")/../..")
IMAGES=https://cloud.debian.org/images/cloud/trixie/latest
IMAGE=debian-13-generic-amd64.qcow2
NIC_MAC=52:54:00:50:56:45
QEMU_PID=''
WORK=''

fail() {
  printf '::error title=Proxmox VE guest::%s\n' "$*"
  exit 1
}

step() {
  printf '\n=== %s\n' "$*"
}

# ==============================================================================
# The machine this runs on
# ==============================================================================

setup_machine() {
  [[ -e /dev/kvm ]] || fail 'This machine has no /dev/kvm'
  # https://github.blog/changelog/2024-04-02-github-actions-hardware-accelerated-android-virtualization-now-available/
  echo 'KERNEL=="kvm", GROUP="kvm", MODE="0666", OPTIONS+="static_node=kvm"' |
    sudo tee /etc/udev/rules.d/99-kvm4all.rules > /dev/null
  sudo udevadm control --reload-rules
  sudo udevadm trigger --name-match=kvm
  sudo udevadm settle
  [[ -r /dev/kvm && -w /dev/kvm ]] || fail 'This user cannot use /dev/kvm'
  sudo apt-get update -qq
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
    qemu-system-x86 qemu-utils cloud-image-utils > /dev/null
}

free_kib() {
  df -k --output=avail "$1" | tail -n 1
}

# Working disks go where the space is: some runners have a second, larger disk.
make_work_dir() {
  local parent=${RUNNER_TEMP:-/var/tmp}
  if mountpoint -q /mnt && (($(free_kib /mnt) > $(free_kib "$parent"))); then
    parent=/mnt/proxmox
    sudo install -d -o "$(id -un)" "$parent"
  fi
  WORK=$(mktemp -d "$parent/work.XXXXXX")
  df -h "$WORK"
}

# ==============================================================================
# The Proxmox VE guest
# ==============================================================================

# start_guest <disk> [QEMU option ...]
# The guest's bridge vmbr0 ends in QEMU's own network. Its DHCP server also answers
# the VMs behind that bridge, and the guest has a fixed address outside its range.
# Without a boot index the BIOS can pick an added empty disk and stop there.
# The UUID and the disk serials identify the machine; without the options it has none.
start_guest() {
  qemu-system-x86_64 -name proxmox -machine q35,accel=kvm -cpu host -smp "$(nproc)" -m 12G \
    -uuid "$(< /proc/sys/kernel/random/uuid)" \
    -display none -monitor none \
    -chardev "file,id=console,path=$LOGS/proxmox-console.log,append=on" -serial chardev:console \
    -netdev user,id=net0,ipv6=off,net=10.0.2.0/24,dhcpstart=10.0.2.50,hostfwd=tcp:127.0.0.1:2222-10.0.2.10:22 \
    -device "virtio-net-pci,netdev=net0,mac=$NIC_MAC,addr=0x10" \
    -drive "file=$1,format=qcow2,if=none,id=system,cache=unsafe,discard=unmap,detect-zeroes=unmap" \
    -device virtio-blk-pci,drive=system,bootindex=1,serial=su-system \
    "${@:2}" < /dev/null &
  QEMU_PID=$!
  wait_for_boot ''
}

guest() {
  ssh -i "$DISKS/key" -p 2222 -o UserKnownHostsFile="$DISKS/known_hosts" -o StrictHostKeyChecking=yes \
    -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 \
    -o ServerAliveCountMax=20 -o LogLevel=ERROR root@127.0.0.1 "$@"
}

boot_id() {
  guest cat /proc/sys/kernel/random/boot_id < /dev/null 2> "$LOGS/ssh-error.log" || true
}

# wait_for_boot <boot id before the restart>: the limit only ends a run that hangs.
wait_for_boot() {
  local deadline=$((SECONDS + 900)) now=''
  until [[ -n "$now" && "$now" != "$1" ]]; do
    kill -0 "$QEMU_PID" 2> /dev/null || fail 'QEMU stopped while the guest was starting'
    ((SECONDS < deadline)) || fail "The guest does not answer: $(< "$LOGS/ssh-error.log")"
    sleep 3
    now=$(boot_id)
  done
}

restart_guest() {
  local before
  before=$(boot_id)
  # The connection can end before the command does.
  guest systemctl reboot < /dev/null || true
  wait_for_boot "$before"
}

stop_guest() {
  guest systemctl poweroff < /dev/null || true
  wait "$QEMU_PID" || fail 'QEMU did not end cleanly'
  QEMU_PID=''
}

# Runs one of the functions below in the guest.
in_guest() {
  guest "$(declare -f "$1"); set -Eeuo pipefail; $1" < /dev/null
}

# The next three follow https://pve.proxmox.com/wiki/Install_Proxmox_VE_on_Debian_13_Trixie
install_kernel() {
  export DEBIAN_FRONTEND=noninteractive
  local keyring=/usr/share/keyrings/proxmox-archive-keyring.gpg
  # Reports a warning as a failure; the login already proves what is needed.
  cloud-init status --wait || true
  touch /etc/cloud/cloud-init.disabled
  systemctl disable --now unattended-upgrades.service apt-daily.timer apt-daily-upgrade.timer
  printf '127.0.0.1 localhost\n10.0.2.10 pve.test.invalid pve\n' > /etc/hosts
  hostname --ip-address

  curl -fsSL --retry 3 -o "$keyring" https://enterprise.proxmox.com/debian/proxmox-archive-keyring-trixie.gpg
  # The checksum is the one published in the guide.
  echo "136673be77aba35dcce385b28737689ad64fd785a797e57897589aed08db6e45  $keyring" | sha256sum -c
  printf '%s\n' 'Types: deb' 'URIs: http://download.proxmox.com/debian/pve' 'Suites: trixie' \
    'Components: pve-no-subscription' "Signed-By: $keyring" > /etc/apt/sources.list.d/pve-install-repo.sources
  printf '%s\n' 'DPkg::Lock::Timeout "300";' 'Acquire::Retries "3";' > /etc/apt/apt.conf.d/90test
  apt-get update -q
  apt-get full-upgrade -y -q -o Dpkg::Options::=--force-confold
  # The kernel brings grub-pc, which asks for its disk and fails without an answer.
  echo 'grub-pc grub-pc/install_devices multiselect /dev/vda' | debconf-set-selections
  apt-get install -y -q proxmox-default-kernel
}

install_proxmox() {
  export DEBIAN_FRONTEND=noninteractive
  local nic
  uname -r | grep -e '-pve$'
  echo 'postfix postfix/main_mailer_type select Local only' | debconf-set-selections
  # The last two read the screens of VMs without a serial console.
  apt-get install -y -q proxmox-ve postfix open-iscsi chrony tesseract-ocr imagemagick
  apt-get remove -y -q linux-image-amd64 'linux-image-6.12*'
  update-grub
  apt-get clean

  # Proxmox VE manages the network with ifupdown2, the cloud image with networkd.
  nic=$(ip -o route get 10.0.2.2 | sed -nE 's/.* dev ([^ ]+).*/\1/p')
  test -n "$nic"
  printf '%s\n' 'auto lo' 'iface lo inet loopback' '' "iface $nic inet manual" '' \
    'auto vmbr0' 'iface vmbr0 inet static' ' address 10.0.2.10/24' ' gateway 10.0.2.2' \
    " bridge-ports $nic" ' bridge-stp off' ' bridge-fd 0' '' \
    'auto vmbr1' 'iface vmbr1 inet manual' ' bridge-ports none' ' bridge-stp off' ' bridge-fd 0' \
    > /etc/network/interfaces
  # Proxmox VE would replace the file above with a pending one at the next boot.
  rm -f /etc/network/interfaces.new /etc/netplan/*.yaml
  systemctl mask systemd-networkd.service systemd-networkd-wait-online.service systemd-resolved.service
  rm -f /etc/resolv.conf
  echo 'nameserver 10.0.2.3' > /etc/resolv.conf
}

verify_proxmox() {
  local try
  for try in {1..60}; do
    if pvesh get /cluster/resources > /dev/null 2>&1; then break; fi
    sleep 2
  done
  echo "Proxmox VE answered at try $try"
  pveversion
  pvesh get /cluster/resources
  ip link show dev vmbr0
  ip link show dev vmbr1
  curl -fsS --retry 3 -o /dev/null https://www.debian.org/
  fstrim /
}

# Cloud-init gives the guest its fixed address and both SSH keys. The keys only open
# this throwaway guest, on this machine's loopback address.
make_seed() {
  ssh-keygen -q -t ed25519 -N '' -C test -f "$DISKS/key"
  ssh-keygen -q -t ed25519 -N '' -C test -f "$WORK/host_key"
  printf '[127.0.0.1]:2222 %s\n' "$(cut -d ' ' -f 1,2 "$WORK/host_key.pub")" > "$DISKS/known_hosts"
  cat > "$WORK/user-data" << EOF
#cloud-config
hostname: pve
manage_etc_hosts: false
disable_root: false
ssh_authorized_keys:
  - $(< "$DISKS/key.pub")
ssh_keys:
  ed25519_private: |
$(sed 's/^/    /' "$WORK/host_key")
EOF
  cat > "$WORK/network-config" << EOF
version: 2
ethernets:
  nic:
    match:
      macaddress: "$NIC_MAC"
    addresses: [10.0.2.10/24]
    routes:
      - to: default
        via: 10.0.2.2
    nameservers:
      addresses: [10.0.2.3]
EOF
  printf 'instance-id: proxmox\n' > "$WORK/meta-data"
  cloud-localds --network-config="$WORK/network-config" "$WORK/seed.img" "$WORK/user-data" "$WORK/meta-data"
}

# ==============================================================================
# Commands
# ==============================================================================

prepare() {
  rm -rf "$DISKS"
  mkdir -p "$DISKS"
  LOGS=$WORK

  step 'Download Debian 13'
  curl -fsSL --retry 3 -o "$WORK/$IMAGE" "$IMAGES/$IMAGE"
  curl -fsSL --retry 3 -o "$WORK/SHA512SUMS" "$IMAGES/SHA512SUMS"
  (cd "$WORK" && grep -F "  $IMAGE" SHA512SUMS | sha512sum -c)
  qemu-img resize -q "$WORK/$IMAGE" 64G
  make_seed

  step 'Install the Proxmox VE kernel'
  start_guest "$WORK/$IMAGE" -drive "file=$WORK/seed.img,format=raw,if=virtio,readonly=on"
  in_guest install_kernel
  restart_guest
  step 'Install Proxmox VE'
  in_guest install_proxmox
  restart_guest
  step 'Check Proxmox VE'
  in_guest verify_proxmox
  stop_guest

  step 'Pack the disk'
  qemu-img convert -c -W -O qcow2 -o compression_type=zstd "$WORK/$IMAGE" "$DISKS/proxmox.qcow2"
  ls -lh "$DISKS"
}

# Starts a copy of the prepared disk with an empty second one and this checkout.
start_proxmox() {
  mkdir -p "$LOGS"
  chmod 600 "$DISKS/key"
  qemu-img create -q -f qcow2 -b "$DISKS/proxmox.qcow2" -F qcow2 "$WORK/system.qcow2"
  qemu-img create -q -f qcow2 "$WORK/data.qcow2" 100G

  step 'Start Proxmox VE'
  start_guest "$WORK/system.qcow2" \
    -drive "file=$WORK/data.qcow2,format=qcow2,if=none,id=data,cache=unsafe,discard=unmap,detect-zeroes=unmap" \
    -device virtio-blk-pci,drive=data,serial=vmdata
  tar -C "$ROOT" --exclude=./.git --owner=0 --group=0 -cz . |
    guest 'mkdir -p /root/checkout /root/evidence && tar -xz -C /root/checkout'
}

check() {
  local group=$1
  start_proxmox
  guest bash /root/checkout/tests/vm-installs/installers.sh "$group" /root/evidence < /dev/null ||
    fail "The $group installers failed, see above"
}

# run.sh stays on this machine, because evidence has to leave the guest while it runs.
suites() {
  local group=$1
  start_proxmox
  export DISKS
  export -f guest
  "$ROOT/tests/guest-suites/run.sh" "$group" "$LOGS" || fail "The $group suites failed, see above"
}

finish() {
  local status=$?
  trap - EXIT ERR
  set +e
  if [[ -n "$QEMU_PID" ]]; then
    if ((status != 0)); then
      guest 'journalctl -b --no-pager > /root/evidence/proxmox-journal.log; tar -C /root/evidence -cz .' < /dev/null |
        tar -xz -C "$LOGS"
    fi
    kill "$QEMU_PID"
    wait "$QEMU_PID"
  fi
  if ((status != 0)) && [[ -s "${LOGS:-}/proxmox-console.log" ]]; then
    printf '::group::Last lines of the Proxmox VE console\n'
    tail -n 60 "$LOGS/proxmox-console.log"
    printf '::endgroup::\n'
  fi
  if [[ -n "$WORK" ]]; then
    df -h "$WORK"
    rm -rf "$WORK"
  fi
  exit "$status"
}

usage() {
  printf 'usage: %s prepare <disk-dir> | check|suites <disk-dir> <evidence-dir> <group>\n' "$0" >&2
  exit 64
}

main() {
  case "${1-} $#" in
    'prepare 2' | 'check 4' | 'suites 4') ;;
    *) usage ;;
  esac
  DISKS=$2 LOGS=${3-}
  trap finish EXIT
  trap 'printf "Failed at line %s: %s\n" "$LINENO" "$BASH_COMMAND" >&2' ERR
  setup_machine
  make_work_dir
  "$1" "${@:4}"
}

main "$@"
