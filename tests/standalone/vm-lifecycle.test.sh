#!/usr/bin/env bash
# The real VM bootstrap from start to finish: order of effects, failures, and every wrapper.
set -euo pipefail

ROOT=$(realpath "$(dirname "${BASH_SOURCE[0]}")/../..")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export ROOT work LC_ALL=C TMPDIR="$work/tmp" REPO_BASE=https://repo.test/main FAIL='' PATH="$work/bin:$PATH"
mkdir "$work/bin" "$TMPDIR"

check() {
  if [[ "$1" == "$2" ]]; then
    printf 'PASS %s\n' "$3"
  else
    printf 'FAIL %s expected <%s>, got <%s>\n' "$3" "$2" "$1" >&2
    [[ ! -f "$work/output" ]] || cat "$work/output" >&2
    exit 1
  fi
}
contains() { check "$([[ "$1" == *"$2"* ]] && printf yes || printf no)" yes "$3"; }

# --- Stubs: the outside world of a PVE host. FAIL names the one step that fails. ---
stub() {
  {
    printf '%s\n' '#!/usr/bin/env bash' 'effect() { echo "$*" >> "$work/effects"; }'
    cat
  } > "$work/bin/$1"
  chmod +x "$work/bin/$1"
}
stub curl << 'STUB'
url=${!#} output=''
while (($#)); do
  [[ "$1" != -o ]] || output=$2
  shift
done
case "$url" in
  "$REPO_BASE"/*)
    file=${url#"$REPO_BASE"/}
    effect "fetch ${file##*/}"
    case "$FAIL" in
      "fetch ${file##*/}")
        echo 'touch "$work/partial-ran"'
        exit 22
        ;;
      "cut ${file##*/}")
        echo 'touch "$work/partial-ran"; if true; then'
        exit 0
        ;;
      "empty ${file##*/}") exit 0 ;;
    esac
    cat "$ROOT/$file"
    ;;
  # Indexes some wrappers read to find the current image.
  https://version.home-assistant.io/*) printf '{\n  "hassos": {\n    "ova": "14.2"\n  }\n}\n' ;;
  */images/iso/) echo '<a href="turnkey-wordpress-18.2-bookworm-amd64.iso">' ;;
  *)
    [[ -n "$output" ]] || exit 22
    effect image
    echo 'disk image' > "$output"
    [[ "$FAIL" != image ]] || exit 22
    ;;
esac
STUB
stub qm << 'STUB'
images=$(find "$TMPDIR" -name 'vm-image.*' | wc -l)
effect "qm $1, images $images"
{ printf '%s' "$1"; printf ' <%s>' "${@:2}"; printf '\n'; } >> "$work/qm"
[[ "$FAIL" != "qm $1" ]] || exit 5
case "$1" in
  start) touch "$work/running" ;;
  status) if [[ -f "$work/running" && "$FAIL" != crashed ]]; then echo 'status: running'; else echo 'status: stopped'; fi ;;
esac
STUB
stub pvesm << 'STUB'
effect storage
printf 'Name Type Status Total Used Available %%\nlocal-lvm lvmthin active 100 50 50 50.00%%\n'
[[ "$FAIL" != storage ]] || exit 2
STUB
stub pvesh << 'STUB'
[[ "$FAIL" != id ]] || exit 2
case "$2" in
  /cluster/nextid) echo 100 ;;
  /cluster/resources) echo '[]' ;;
esac
STUB
stub openssl << 'STUB'
[[ "$FAIL" != random ]] || exit 1
printf 'ab%.0s' $(seq "$3")
STUB
stub id << 'STUB'
if [[ "$FAIL" == root ]]; then echo 1000; else echo 0; fi
STUB
stub qemu-img <<< "echo '{\"virtual-size\": 2147483648}'"
stub lvs <<< 'echo "  root"'
stub ip <<< 'exit 0'
stub pveversion <<< 'echo pve-manager/9.0.3/x'
stub dpkg <<< 'echo amd64'
# Accepts what a dialog offers: yes, the text already filled in, or the marked (else the first) entry.
stub whiptail << 'STUB'
arguments=("$@")
for i in "${!arguments[@]}"; do
  case "${arguments[i]}" in
    --yesno | --msgbox) exit 0 ;;
    ON)
      printf '%s' "${arguments[i - 2]}" >&2
      exit 0
      ;;
  esac
done
number='^[0-9]+$'
for ((i = 2; i < ${#arguments[@]}; i++)); do
  if [[ "${arguments[i - 2]}" =~ $number && "${arguments[i - 1]}" =~ $number ]]; then
    # Height and width; a menu has its list height here, an input box its text.
    if [[ " $* " == *' --menu '* ]]; then i=$((i + 1)); fi
    printf '%s' "${arguments[i]}" >&2
    exit 0
  fi
done
exit 1
STUB

launch() { # script
  rm -rf "$work/tmp" "$work/running" "$work/partial-ran" "$work/qm" "$work/effects"
  mkdir "$work/tmp"
  : > "$work/effects"
  : > "$work/qm"
  status=0
  bash "$1" < /dev/null > "$work/output" 2>&1 || status=$?
  output=$(< "$work/output")
}
leftover_images() { find "$TMPDIR" -name 'vm-image.*' | wc -l; }

# --- Lifecycle ---
cat > "$work/wrapper.sh" << 'WRAPPER'
#!/usr/bin/env bash
APP=Fake
VM_URL=https://images.test/disk.qcow2
function pre_build_script() {
  echo menu >> "$work/effects"
  [[ "$FAIL" != menu ]] || return 7
  VM_VMID=$(get_valid_nextid) || return $?
  VM_CLOUD_INIT=yes
}
function post_install_script() {
  echo "hook $VM_PASSWORD" >> "$work/effects"
  [[ "$FAIL" != hook ]] || return 9
}
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/vm")
WRAPPER

password=$(printf 'ab%.0s' {1..12})
steps=('fetch vm' 'fetch core.func' 'fetch error_handler.func' 'fetch tools.func' 'fetch vm.func' menu storage image
  'qm create, images 1' 'qm resize, images 1' 'qm start, images 0' 'qm status, images 0' "hook $password")
until_step() { printf '%s\n' "${steps[@]:0:$1}"; }

launch "$work/wrapper.sh"
check "$status" 0 'a VM is created from start to finish'
check "$(< "$work/effects")" "$(until_step 13)" 'every step runs once and in order'
contains "$output" "$password" 'the generated password is shown'

# failing step|exit status|number of steps reached
while IFS='|' read -r FAIL expected reached; do
  launch "$work/wrapper.sh"
  check "$status" "$expected" "'$FAIL' ends the run with its status"
  check "$(< "$work/effects")" "$(until_step "$reached")" "nothing follows '$FAIL'"
  check "$([[ -e "$work/partial-ran" ]] && printf ran || printf ignored)" ignored "'$FAIL' runs no partial library"
  if ((reached > 9)); then
    contains "$output" 'VM 100 was created and is still there' "the VM left by '$FAIL' is reported"
    contains "$output" "$password" "the VM left by '$FAIL' can still be used"
  else
    check "$(leftover_images)" 0 "'$FAIL' leaves no downloaded image"
    check "$([[ "$output" == *'is still there'* ]] && printf yes || printf no)" no "'$FAIL' claims no VM"
  fi
done << 'CASES'
fetch core.func|111|2
cut error_handler.func|111|3
empty tools.func|111|4
cut vm.func|111|5
root|1|5
random|1|5
menu|7|6
id|69|6
storage|69|7
image|22|8
qm create|5|9
qm resize|5|10
qm start|5|11
qm status|5|12
crashed|1|12
hook|9|13
CASES

FAIL='qm resize'
launch "$work/wrapper.sh"
check "$(leftover_images)" 1 'the image is kept when the VM is incomplete'
contains "$output" "still in $(find "$TMPDIR" -name 'vm-image.*')" 'the kept image is named'
FAIL=''

# --- Every real wrapper with the answers its menus suggest ---
# script|name|BIOS|machine|CPU|media|cloud-init|started
declare -A wrappers=()
while IFS='|' read -r script settings; do wrappers[$script]=$settings; done << 'WRAPPERS'
archlinux-vm|archlinux|ovmf|pc|kvm64|disk|yes|yes
debian-vm|debian|ovmf|pc|kvm64|disk|yes|yes
docker-vm|docker|ovmf|q35|host|disk|yes|yes
haos-vm|haos|ovmf|pc|kvm64|disk|no|yes
nextcloud-vm|turnkey-nextcloud-vm|seabios|pc|kvm64|installer|no|no
opnsense-vm|opnsense|seabios|pc|kvm64|installer|no|no
owncloud-vm|owncloud|seabios|pc|kvm64|installer|no|no
proxmox-ve-vm|pve|ovmf|pc|host|disk|yes|yes
turnkey|turnkey|seabios|pc|kvm64|installer|no|no
ubuntu2204-vm|ubuntu|ovmf|pc|kvm64|disk|yes|yes
ubuntu2404-vm|ubuntu|ovmf|pc|kvm64|disk|yes|yes
WRAPPERS

export var_cpu=3 var_ram=3333 var_disk=77
for path in "$ROOT"/scripts/vm/*.sh; do
  script=$(basename "$path" .sh)
  check "${wrappers[$script]:+listed}" listed "$script has expected settings in this test"
  IFS='|' read -r name bios machine cpu media cloud_init started <<< "${wrappers[$script]}"
  launch "$path"
  check "$status" 0 "$script completes"
  created=$(grep '^create ' "$work/qm")
  for option in '<100>' '<--cores> <3>' '<--memory> <3333>' "<--name> <$name>" "<--bios> <$bios>" "<--machine> <$machine>" "<--cpu> <$cpu>"; do
    contains "$created" "$option" "$script creates its VM with $option"
  done
  if [[ "$media" == installer ]]; then
    contains "$created" '<--scsi0> <local-lvm:77> <--scsi1>' "$script installs to an empty 77G disk"
  else
    contains "$(< "$work/qm")" 'resize <100> <scsi0> <77G>' "$script grows its disk to 77G"
  fi
  check "$([[ "$created" == *cloudinit* ]] && printf yes || printf no)" "$cloud_init" "$script cloud-init"
  check "$([[ -f "$work/running" ]] && printf yes || printf no)" "$started" "$script starts its VM"
  check "$(leftover_images)" 0 "$script deletes the downloaded image"
  # OPNsense serves DHCP as soon as it runs, so a host reboot must not start it.
  contains "$created" "<--onboot> <$([[ "$script" == opnsense-vm ]] && printf 0 || printf 1)>" "$script start with the host"
done
