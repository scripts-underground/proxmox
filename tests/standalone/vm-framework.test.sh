#!/usr/bin/env bash
# VM helpers from misc/vm.func against recorded PVE commands, with real xz and bzip2.
set -euo pipefail

ROOT=$(realpath "$(dirname "${BASH_SOURCE[0]}")/../..")
work=$(mktemp -d)
export work LC_ALL=C TMPDIR="$work/tmp" BUILD_LOG="$work/log" PATH="$work/bin:$PATH"
mkdir "$work/bin" "$TMPDIR"
for library in core tools vm; do
  # shellcheck source=/dev/null
  source "$ROOT/misc/$library.func"
done
trap 'rm -rf "$work"' EXIT # after sourcing: core.func sets its own EXIT trap
load_functions
vm_init_colors

check() {
  if [[ "$1" == "$2" ]]; then
    printf 'PASS %s\n' "$3"
  else
    printf 'FAIL %s expected <%s>, got <%s>\n' "$3" "$2" "$1" >&2
    exit 1
  fi
}
contains() { check "$([[ "$1" == *"$2"* ]] && printf yes || printf no)" yes "$3"; }
lacks() { check "$([[ "$1" == *"$2"* ]] && printf yes || printf no)" no "$3"; }

# Every stub records its arguments; FAIL names the commands that fail.
export FAIL='' NEXTID=100 GUESTS='[]' VOLUMES='  root' STORAGES='' ANSWER='' ANSWER_STATUS=0
export IMAGE_BYTES=3221225472 VM_STATE=running USER_ID=0 ARCH=amd64
stub() {
  {
    printf '%s\n' '#!/usr/bin/env bash' 'name=$(basename "$0")' \
      '{ printf "%s" "$name"; printf " <%s>" "$@"; printf "\n"; } >> "$work/effects"' \
      'fails() { [[ " $FAIL " == *" $1 "* ]]; }'
    cat
  } > "$work/bin/$1"
  chmod +x "$work/bin/$1"
}
stub qm << 'STUB'
[[ "$1" != status ]] || echo "status: $VM_STATE"
! fails "qm-$1" || exit 5
STUB
stub pvesh << 'STUB'
case "$2" in
  /cluster/nextid) echo "$NEXTID" ;;
  /cluster/resources) echo "$GUESTS" ;;
esac
! fails "${2##*/}" || exit 2
STUB
stub lvs << 'STUB'
echo "$VOLUMES"
! fails lvs || exit 5
STUB
stub pvesm << 'STUB'
echo "$STORAGES"
! fails pvesm || exit 2
STUB
stub whiptail << 'STUB'
printf '%s' "$ANSWER" >&2
exit "$ANSWER_STATUS"
STUB
stub ip << 'STUB'
[[ "$4" == vmbr0 || "$4" == vmbr1 ]]
STUB
stub openssl << 'STUB'
! fails openssl || exit 1
printf 'ab%.0s' $(seq "$3")
STUB
stub curl << 'STUB'
while (($#)); do
  [[ "$1" != -o ]] || cp "$work/served" "$2"
  shift
done
! fails curl || exit 22
STUB
# The child node comes first, as in the output of current qemu-img versions.
stub qemu-img << 'STUB'
! fails qemu-img || exit 1
printf '{"children": [{"name": "file", "info": {"virtual-size": 197120}}], "virtual-size": %s, "format": "qcow2"}\n' "$IMAGE_BYTES"
STUB
stub pveversion <<< 'echo pve-manager/9.0.3/x'
stub id <<< 'echo "$USER_ID"'
stub dpkg <<< 'echo "$ARCH"'

# Runs one function in this shell, so the variables it sets stay visible.
attempt() {
  : > "$work/effects"
  status=0
  "$@" > "$work/out" 2> "$work/err" || status=$?
  out=$(< "$work/out")
  err=$(< "$work/err")
  effects=$(< "$work/effects")
}

# --- Host validation ---
attempt vm_validate
check "$status" 0 'a PVE host with root and amd64 is accepted'
USER_ID=1000 attempt vm_validate
check "$status" 1 'a normal user is refused'
ARCH=arm64 attempt vm_validate
check "$status" 1 'another architecture is refused'
rm "$work/bin/pveversion"
if ! command -v pveversion > /dev/null; then
  attempt vm_validate
  check "$status" 1 'a host without PVE is refused'
fi

# --- VM IDs ---
next_id() { # expected ID, description, optional first ID
  attempt get_valid_nextid ${3:+"$3"}
  check "$status:$out" "0:$1" "$2"
}
next_id 100 'the ID the cluster suggests is used'
GUESTS='[{"id":"qemu/1000","vmid":1000},{"name":"vm100","vmid":"101"}]' next_id 100 'other IDs and names do not block an ID'
GUESTS='[{"node":"other","type":"qemu","vmid":100},{"type":"lxc","vmid":101}]' VOLUMES=$'  root\n  vm-102-disk-0' \
  next_id 103 'IDs of guests on any node and of leftover volumes are skipped'
next_id 200 'a first ID can be given' 200
for failing in nextid resources lvs; do
  FAIL=$failing attempt get_valid_nextid
  check "$status:$out" 69: "no ID is printed when $failing fails"
done
GUESTS='no answer' attempt get_valid_nextid
check "$status:$out" 69: 'no ID is printed for an unreadable guest list'
NEXTID='' attempt get_valid_nextid
check "$status:$out" 65: 'no ID is printed when the cluster suggests none'

GUESTS='[{"vmid":100}]' attempt vm_id_available 100
check "$status" 1 'an ID in use is reported as 1'
GUESTS='[{"vmid":100}]' attempt vm_id_available 101
check "$status" 0 'a free ID is reported as 0'
for id in '' abc 099 99 -100 1000000000 '100 101'; do
  attempt vm_id_available "$id"
  check "$status" 65 "'$id' is reported as malformed"
  contains "$err" 'Invalid VM ID' "'$id' is explained"
done
FAIL=resources attempt vm_id_available 100
check "$status" 69 'a failed query is neither free nor in use'

# --- MAC address ---
attempt vm_generate_mac
check "$status:$GEN_MAC" 0:02:AB:AB:AB:AB:AB 'the MAC address is formatted'
FAIL=openssl attempt vm_generate_mac
check "$status" 1 'a MAC address needs random bytes'

# --- Settings ---
# A fresh set of settings, then the given function. NAME=value arguments replace settings.
with_settings() {
  local target=$1 setting
  shift
  unset VM_MACHINE VM_CPU VM_DISK_CACHE VM_BIOS VM_CLOUD_INIT VM_START VM_ONBOOT VM_MEDIA VM_VLAN VM_MTU VM_DISK_SIZE VM_CORE_COUNT \
    VM_RAM_SIZE VM_HN VM_BRG VM_WAN_BRG VM_OSTYPE VM_MAC VM_PASSWORD
  # shellcheck disable=SC2034 # vm.func reads these
  VM_VMID=100 VM_STORAGE=local-lvm VM_FILE=/stage/image VM_URL=https://images.test/disk GEN_MAC=02:00:00:00:00:01
  # shellcheck disable=SC2034 # vm.func reads these
  _vm_password_generated='' _vm_image_stage='' _vm_created_id=''
  for setting in "$@"; do printf -v "${setting%%=*}" '%s' "${setting#*=}"; done
  attempt "$target"
}
with_settings vm_check_settings
check "$status" 0 'empty settings get their defaults'
for setting in 'VM_MACHINE= -machine q35' 'VM_CPU= -cpu host' 'VM_DISK_CACHE=cache=writethrough,' VM_BIOS=uefi VM_CLOUD_INIT=maybe \
  VM_START=1 VM_ONBOOT=0 VM_MEDIA=iso VM_VLAN=,tag=30 VM_MTU=big VM_DISK_SIZE=10 VM_DISK_SIZE=0G VM_VMID= VM_VMID=abc; do
  with_settings vm_check_settings "$setting"
  check "$status" 65 "$setting is refused"
  contains "$err" "${setting%%=*}" "$setting is named in the message"
done
for setting in VM_BRG=vmbr9 VM_WAN_BRG=vmbr9; do
  with_settings vm_check_settings "$setting"
  check "$status" 65 "$setting is refused when the bridge is missing"
  contains "$err" "'vmbr9' does not exist" "$setting is explained"
done

pre_build_script() { return 7; }
with_settings vm_setup VM_BIOS=uefi
check "$status" 7 'a failed settings menu ends the setup'
pre_build_script() { VM_BRG=vmbr1; }
with_settings vm_setup
check "$status:$VM_BRG" 0:vmbr1 'the settings menu can change settings'

# --- Storage ---
header='Name        Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %'
thin='local-lvm  lvmthin     active         4194304         3145728         1048576   75.00%'
directory='images         dir     active        20971520        10485760        10485760   50.00%'
inactive='nas            nfs   inactive               0               0               0    0.00%'
disabled='old            dir   disabled               0               0               0      N/A'
one="$header"$'\n'"$thin"$'\n'"$inactive"$'\n'"$disabled"
two="$one"$'\n'"$directory"

VM_STORAGE='' STORAGES=$one
attempt vm_select_storage
check "$status:$VM_STORAGE" 0:local-lvm 'the only active storage is used'
lacks "$effects" whiptail 'the only active storage needs no question'
VM_STORAGE='' STORAGES=$two ANSWER=images
attempt vm_select_storage
check "$status:$VM_STORAGE" 0:images 'the user chooses between storages'
contains "$effects" '<local-lvm> <  Type: lvmthin    Free:    1.00GB > <ON> <images>' 'the first storage is preselected'
contains "$effects" ' <OFF>' 'the other storage is not preselected'
lacks "$effects" '<nas>' 'an inactive storage is not offered'
lacks "$effects" '<old>' 'a disabled storage is not offered'
VM_STORAGE='' ANSWER='' ANSWER_STATUS=1
attempt vm_select_storage
check "$status:$VM_STORAGE" 1: 'cancelling selects no storage'
ANSWER_STATUS=0
VM_STORAGE=images
attempt vm_select_storage
check "$status:$VM_STORAGE" 0:images 'a preselected storage is kept'
lacks "$effects" whiptail 'a preselected storage needs no question'
VM_STORAGE=nas
attempt vm_select_storage
check "$status:$VM_STORAGE" 65: 'a preselected inactive storage is refused'
VM_STORAGE='' STORAGES="$header"$'\n'"$inactive"
attempt vm_select_storage
check "$status:$VM_STORAGE" 69: 'no active storage is an error'
VM_STORAGE='' STORAGES=$one
FAIL=pvesm attempt vm_select_storage
check "$status:$VM_STORAGE" 69: 'a failed storage query selects nothing'

# --- Image ---
VM_URL='https://images.test/get?name=disk&version=1'
printf 'disk image contents' > "$work/plain"
download_of() { # description
  attempt vm_download_image
  check "$status" 0 "$1 is accepted"
  cmp "$work/plain" "$VM_FILE"
  check "$(ls "$_vm_image_stage")" image "$1 leaves only the usable image"
  contains "$effects" "<$VM_URL>" "$1 is requested by its exact URL"
  attempt _vm_remove_image
  check "$status:$VM_FILE:$(ls "$TMPDIR")" 0:: "$1 can be deleted"
}
cp "$work/plain" "$work/served"
download_of 'an uncompressed image'
xz -c "$work/plain" > "$work/served"
download_of 'an xz image without a file extension'
bzip2 -c "$work/plain" > "$work/served"
download_of 'a bzip2 image without a file extension'

no_image() { # expected status, description
  VM_FILE=stale
  attempt vm_download_image
  check "$status:$VM_FILE" "$1:" "$2 gives no image"
  [[ -z "$_vm_image_stage" ]] || _vm_remove_image
}
xz -c "$work/plain" > "$work/whole"
head -c 40 "$work/whole" > "$work/served"
no_image 1 'a cut-off xz file'
bzip2 -c "$work/plain" > "$work/whole"
head -c 40 "$work/whole" > "$work/served"
no_image 2 'a cut-off bzip2 file'
: > "$work/served"
no_image 65 'an empty file'
cp "$work/plain" "$work/served"
FAIL=curl no_image 22 'a failed download'
VM_URL='' no_image 65 'a missing URL'
check "$effects" '' 'a missing URL is not requested'
TMPDIR="$work/missing" no_image 1 'a missing temporary directory'
lacks "$effects" curl 'nothing is downloaded without a place for it'

# --- Creation ---
settings_and_create() { vm_check_settings && vm_create; }
create() { with_settings settings_and_create "$@"; }

create
check "$status:$_vm_created_id" 0:100 'a VM is created with default settings'
check "$(grep '^qm' <<< "$effects")" "$(
  printf '%s' 'qm <create> <100> <--agent> <1> <--tablet> <0> <--localtime> <1> <--machine> <pc> <--cpu> <kvm64> <--bios> <ovmf>' \
    ' <--cores> <2> <--memory> <2048> <--name> <vm> <--net0> <virtio,bridge=vmbr0,macaddr=02:00:00:00:00:01>' \
    ' <--onboot> <1> <--ostype> <l26> <--scsihw> <virtio-scsi-pci> <--serial0> <socket>' \
    ' <--efidisk0> <local-lvm:1,efitype=4m,pre-enrolled-keys=0>' \
    ' <--scsi0> <local-lvm:0,import-from=/stage/image> <--boot> <order=scsi0>'
  printf '\nqm <resize> <100> <scsi0> <10G>'
)" 'the default VM has exactly these options'

create VM_MACHINE=q35 VM_CPU=host VM_BIOS=seabios VM_DISK_CACHE=writethrough VM_VLAN=30 VM_MTU=1400 \
  VM_MAC=02:11:22:33:44:55 VM_CORE_COUNT=4 VM_RAM_SIZE=8192 VM_HN=box VM_OSTYPE=other VM_BRG=vmbr1 VM_WAN_BRG=vmbr0
check "$status" 0 'a VM is created with chosen settings'
for option in '<--machine> <q35>' '<--cpu> <host>' '<--bios> <seabios>' '<--cores> <4>' '<--memory> <8192>' '<--name> <box>' \
  '<--ostype> <other>' '<--net0> <virtio,bridge=vmbr1,macaddr=02:11:22:33:44:55,tag=30,mtu=1400>' '<--net1> <virtio,bridge=vmbr0>' \
  '<--scsi0> <local-lvm:0,import-from=/stage/image,cache=writethrough>'; do
  contains "$effects" "$option" "the VM gets $option"
done
lacks "$effects" efidisk0 'SeaBIOS gets no EFI disk'
lacks "$effects" cloudinit 'cloud-init is off by default'

create VM_ONBOOT=no
contains "$effects" '<--onboot> <0>' 'a VM can be kept from starting with the host'

create VM_CLOUD_INIT=no
lacks "$effects" cloudinit '"no" attaches no cloud-init drive'
lacks "$effects" cipassword '"no" sets no password'
for start in yes no; do
  create VM_CLOUD_INIT=yes VM_START="$start"
  check "${#VM_PASSWORD}" 24 "a password is generated with VM_START=$start"
  contains "$effects" "<--scsi2> <local-lvm:cloudinit> <--ciuser> <root> <--cipassword> <$VM_PASSWORD> <--ipconfig0> <ip=dhcp>" \
    "cloud-init is configured with VM_START=$start"
done
create VM_CLOUD_INIT=yes 'VM_PASSWORD=my own'
contains "$effects" '<--cipassword> <my own>' 'a supplied password is kept'

IMAGE_BYTES=99999999999 create VM_MEDIA=installer VM_DISK_SIZE=32G VM_BIOS=seabios
check "$status" 0 'an installer is not compared with the disk size'
contains "$effects" '<--scsi0> <local-lvm:32> <--scsi1> <local-lvm:0,import-from=/stage/image> <--boot> <order=scsi1;scsi0>' \
  'an installer gets an empty first disk and boots before it'
lacks "$effects" '<resize>' 'an empty disk already has its size'

create VM_DISK_SIZE=3G
check "$status" 0 'a disk of exactly the image size is accepted'
lacks "$effects" '<resize>' 'a disk of exactly the image size is not resized'
create VM_DISK_SIZE=2G
check "$status" 65 'a disk smaller than the image is refused'
contains "$err" 'needs 3G' 'the needed size is named'
lacks "$effects" 'qm ' 'a disk smaller than the image creates nothing'

for failing in 'qemu-img 65' 'openssl 1' 'qm-create 5'; do
  FAIL=${failing% *} create VM_CLOUD_INIT=yes
  check "$status:$_vm_created_id" "${failing#* }:" "no VM exists after ${failing% *} failed"
  lacks "$effects" '<resize>' "nothing follows a failed ${failing% *}"
done
IMAGE_BYTES=null create
check "$status" 65 'a file without a disk size is refused'
FAIL=qm-resize create
check "$status:$_vm_created_id" 5:100 'a failed resize is reported and the VM remembered'

# --- Start and completion ---
with_settings vm_start VM_START=yes
check "$status:$effects" '0:qm <start> <100>' 'the VM is started'
with_settings vm_start VM_START=no
check "$status:$effects" 0: 'the VM is not started when the user said no'
FAIL=qm-start with_settings vm_start VM_START=yes
check "$status" 5 'a failed start is reported'

post_install_script() { echo "hook with $VM_PASSWORD"; }
with_settings vm_complete VM_START=yes VM_PASSWORD=secret _vm_password_generated=yes
check "$status" 0 'a running VM completes'
contains "$out" 'password: ' 'a generated password is shown'
contains "$out" 'hook with secret' 'the hook can read the password'
with_settings vm_complete VM_START=yes VM_PASSWORD=secret
lacks "$out" 'password: ' 'a supplied password is not shown'
VM_STATE=stopped with_settings vm_complete VM_START=no VM_PASSWORD=secret
check "$status" 0 'a stopped VM completes when the user did not want it started'
for pair in 'yes stopped' 'no running'; do
  VM_STATE=${pair#* } with_settings vm_complete VM_START="${pair% *}" VM_PASSWORD=secret
  check "$status" 1 "VM_START=${pair% *} with a ${pair#* } VM is a failure"
  lacks "$out" 'hook with' "VM_START=${pair% *} with a ${pair#* } VM does not report success"
done
FAIL=qm-status with_settings vm_complete VM_START=yes VM_PASSWORD=secret
check "$status" 5 'an unreadable VM status is a failure'
post_install_script() { return 9; }
with_settings vm_complete VM_START=yes
check "$status" 9 'a failed hook is a failure'
