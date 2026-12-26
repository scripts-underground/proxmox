#!/usr/bin/env bash
# The part of run.sh that runs as root in the Proxmox VE guest.
#
#     guest.sh prepare <group> <repository> <run id> <attempt> <commit>
#     guest.sh run|finalize|records <suite> <mode>
#
# Only for the throwaway guest that tests/vm-installs/proxmox.sh starts: "prepare"
# takes its empty second disk, installs packages and changes its storages.
set -Eeuo pipefail
umask 022

HERE=$(realpath "$(dirname "${BASH_SOURCE[0]}")")
STATE=/var/lib/scripts-underground
WORK=$STATE/test-workflow-runs/ci
SOURCE=$WORK/source
BUILT_SOURCE=$WORK/source-built
CONTEXTS=$STATE/test-workflow-contexts
EVIDENCE=/root/evidence
export PATH=/usr/local/go/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export DEBIAN_FRONTEND=noninteractive HOME=/root LANG=C.UTF-8
# tests/run refuses a source that has any other file, and Python would add its caches. A
# check that a suite starts before its own environment exists inherits this one.
export PYTHONDONTWRITEBYTECODE=1

GO=go1.25.14.linux-amd64.tar.gz
GO_SHA256=a21ae5633a269bcd7e90cf767e48225633795e99d831742cbf3397064fee7712
DENO=https://github.com/denoland/deno/releases/download/v2.9.6/deno-x86_64-unknown-linux-gnu.zip
DENO_SHA256=394f07f4da2bebe6ce6f1e7ce0fa16429b29b08c35e3fac3fe25972676dff4b2

step() {
  printf '\n=== %s\n' "$*"
}

# describe <command> [argument ...]
describe() {
  python3 -B "$HERE/context.py" "$@"
}

# download <url> <sha256> <file>
download() {
  curl -fsSL --retry 3 -o "$3" "$1"
  sha256sum -c <<< "$2  $3"
}

# wait_for_url <url>: for something that was just started. Only the last try says why.
wait_for_url() {
  local try
  for try in {1..60}; do
    if curl -fs --max-time 5 -o /dev/null "$1"; then return; fi
    sleep 1
  done
  printf 'No answer after %s tries: ' "$try"
  curl -fsS --max-time 5 -o /dev/null "$1"
}

# ==============================================================================
# Preparation
# ==============================================================================

install_packages() {
  local packages=(curl file git gnupg iptables iputils-ping jq openssl sqlite3 unzip xz-utils zip zstd)
  case "$1" in
    # One case of workflow-entrypoints reads the catalogue with the real Ruby.
    guest) packages+=(build-essential nodejs ruby) ;;
    # The PHP and Python packages are what the app suites read settings with.
    inputs) packages+=(php-cli php-vlucas-phpdotenv python3-dotenv python3-watchfiles) ;;
    contribution) packages+=(build-essential bundler libyaml-dev nodejs npm pre-commit ruby-dev zlib1g-dev) ;;
    globnotes) packages+=(chromium chromium-sandbox fonts-liberation) ;;
  esac
  # Proxmox VE brings repositories that need a subscription.
  rm -f /etc/apt/sources.list.d/pve-enterprise.sources /etc/apt/sources.list.d/ceph.sources
  apt-get update -q
  apt-get install -y -q --no-install-recommends "${packages[@]}"
}

# GitHub's network drops ping, and the framework takes that for no internet. The guest
# answers instead; DNS and every download still use the real network. Containers get
# there through the bridge, not through this guest's routing, so the bridge has to show
# their packets to iptables. The probe is on the same bridge as they are.
answer_ping() {
  modprobe br_netfilter
  echo 1 > /sys/class/net/vmbr0/bridge/nf_call_iptables
  iptables -t nat -I PREROUTING -i vmbr0 -p icmp --icmp-type echo-request -j REDIRECT

  # The addresses are those of proxmox.sh, below the range that DHCP hands out.
  ip netns add probe
  ip link add probe type veth peer name eth0 netns probe
  ip link set probe master vmbr0 up
  ip -n probe address add 10.0.2.40/24 dev eth0
  ip -n probe link set eth0 up
  ip -n probe route add default via 10.0.2.2
  ip netns exec probe ping -c 3 -W 2 1.1.1.1
  ip netns exec probe curl -fsS --retry 3 -o /dev/null https://deb.debian.org/debian/dists/trixie/Release
  ip netns delete probe
}

# One volume group on the second disk: a file system for the suites, and a thin pool
# for the containers. A failed suite keeps its container, so the pool has room for all
# containers of a group at once.
make_storage() {
  vgcreate -q su_data /dev/disk/by-id/virtio-vmdata
  lvcreate -q -y -L 24G -n workspace su_data
  lvcreate -q -y --type thin-pool -L 74G -n nested su_data
  # Not a container's, so a suite can prove that it left something alone. The pool also
  # has the layer that the globnotes suite measures only once it holds a volume.
  lvcreate -q -y --type thin -V 1G --thinpool nested -n neighbour su_data
  mkfs.ext4 -q /dev/su_data/workspace
  mkdir -p "$STATE"
  mount /dev/su_data/workspace "$STATE"
  udevadm settle
  # A guest that ever installed an app has the last two, and suites mount over them.
  mkdir -p "$WORK/runs" "$WORK/cache" "$WORK/tools" "$STATE/pve" "$CONTEXTS" "$STATE/update-pending" /run/lock/lxc
  mkdir -m 0700 "$CONTEXTS/custody"

  pvesm add lvmthin su-thin --vgname su_data --thinpool nested --content rootdir
  pvesm add dir su-files --path "$STATE/pve" --content vztmpl
  # Suites name their storages, and none may fall back to the one on the system disk.
  pvesm set local --disable 1
}

get_template() {
  local name
  pveam update
  name=$(pveam available -section system | awk '$2 ~ /^debian-13-standard_.*_amd64\./ { print $2 }' | sort -V | tail -n 1)
  [[ -n "$name" ]]
  pveam download su-files "$name"
}

# The website's tools, and a second copy of the source with what they build.
prepare_contribution() {
  local scratch=$WORK/cache/build
  download "https://go.dev/dl/$GO" "$GO_SHA256" "$WORK/cache/$GO"
  tar -C /usr/local -xzf "$WORK/cache/$GO"
  mkdir "$WORK/cache/gems"
  cp "$SOURCE/Gemfile" "$WORK/cache/gems/"
  (cd "$WORK/cache/gems" && bundle install --jobs 4 --retry 3)

  cp -a "$SOURCE" "$BUILT_SOURCE"
  (cd "$BUILT_SOURCE/services/mcp" && npm ci --no-audit --no-fund)
  # The generators change tracked files, which the admitted source may not have.
  cp -a "$SOURCE" "$scratch"
  (
    cd "$scratch"
    export TMPDIR=$WORK/cache GOTOOLCHAIN=local
    go run -C tools/ast .
    ruby tools/regen-scripts-json.rb
    # The whole website: the MCP suite compares its answers with pages and files of it.
    PAGES_REPO_NWO=scripts-underground/proxmox JEKYLL_ENV=production \
      bundle exec jekyll build --quiet --destination "$BUILT_SOURCE/_site"
  )
  [[ -f "$BUILT_SOURCE/_site/scripts.json" ]]
  [[ -f "$BUILT_SOURCE/_site/agent/v1/manifest.json" ]]
}

prepare_globnotes() {
  download "$DENO" "$DENO_SHA256" "$WORK/cache/deno.zip"
  unzip -q "$WORK/cache/deno.zip" -d "$WORK/tools"
  useradd --system --user-group --no-create-home --shell /usr/sbin/nologin su-gn-browser
  # On a single node these only rewrite their status files, inside what is protected.
  systemctl stop pve-ha-lrm pve-ha-crm
}

prepare() {
  local group=$1
  # It could update the template catalogue while a suite checks that nothing does.
  systemctl stop pve-daily-update.timer pve-daily-update.service
  step 'Install packages'
  install_packages "$group"
  case "$group" in
    guest | contribution) ;; # They make no container.
    *)
      step 'Check the network of the containers'
      answer_ping
      ;;
  esac
  step 'Make the storages'
  make_storage
  get_template
  step 'Make the source and describe the guest'
  describe source
  describe machine "$@"
  step "Prepare the $group suites"
  case "$group" in
    inputs) python3 -B "$HERE/inputs.py" "$WORK/inputs" ;;
    contribution) prepare_contribution ;;
    globnotes) prepare_globnotes ;;
  esac
  df -h / "$STATE"
}

# ==============================================================================
# Apps that a suite expects to find installed
# ==============================================================================

serve_source() {
  local address
  address=$(ip -4 -o address show dev vmbr0 | awk '{ sub(/\/.*/, "", $4); print $4; exit }')
  REPO_BASE=http://$address:8000
  systemctl is-active -q guest-suites-source || systemd-run --quiet --unit guest-suites-source \
    python3 -m http.server 8000 --bind "$address" --directory "$SOURCE"
  wait_for_url "$REPO_BASE/misc/build.func"
}

# install_app <script> <suite> <mode> [NAME=value ...]
# The app's own command, answered by variables, with the container's identity from
# context.py. tests/lib/app_driver.py gives the framework the same ones.
install_app() {
  local script=$1 suite=$2 mode=$3 made log=$EVIDENCE/$1-install.log status=0
  shift 3
  made=$(describe container "$suite" "$mode")
  field() { jq -r ".$1" <<< "$made"; }
  serve_source
  local -a settings=(
    "REPO_BASE=$REPO_BASE" mode=default PHS_SILENT=1 UNATTENDED=1 dev_mode=keep
    "var_ctid=$(field nested.ctid)" "var_hostname=$(field nested.hostname)"
    "var_mac=$(field nested.mac)" "var_tags=$(field nested.tag)"
    "var_cpu=$(field native.cpu)" "var_ram=$(field native.ram)" "var_disk=$(field native.disk)"
    "var_brg=$(field native.bridge)" var_net=dhcp var_ipv6_method=none
    "var_container_storage=$(field native.storage)" "var_template_storage=$(field native.template_storage)"
    var_os=debian var_version=13 var_unprivileged=1 var_nesting=1 var_gpu=no var_timezone=UTC
    var_verbose=yes "var_lxc_tmpdir=$(field native.receiver_tmpdir)"
  )
  # Release lookups share one small limit per address without it.
  if [[ -s /root/github-token ]]; then settings+=("GITHUB_TOKEN=$(< /root/github-token)"); fi
  mkdir -p "$WORK/tmp"
  env -i PATH="$PATH" HOME=/root TERM=xterm-256color TMPDIR="$WORK/tmp" "${settings[@]}" "$@" \
    bash "$SOURCE/scripts/lxc/$script.sh" < /dev/null > "$log" 2>&1 || status=$?
  if ((status != 0)); then
    tail -n 200 "$log"
    printf 'The installation of %s ended with status %s\n' "$script" "$status"
    return "$status"
  fi
  describe lineage "$suite" "$mode"
}

# The probe runs inside the container, which needs the source, its context and the
# creation record at the same paths as out here.
deliver() {
  local suite=$1 mode=$2 made ctid path directories=("$SOURCE" "$CONTEXTS")
  made=$(describe container "$suite" "$mode")
  ctid=$(jq -r .nested.ctid <<< "$made")
  local -a files=("$CONTEXTS/$suite-$mode.json" "$WORK/main.bundle" "$(jq -r .native.lineage <<< "$made")")
  directories+=("$(dirname "${files[2]}")")
  pct exec "$ctid" -- sh -c 'umask 022; mkdir -p "$@"' -- "${directories[@]}"
  pct exec "$ctid" -- install -d -m 1777 "$(jq -r .native.receiver_tmpdir <<< "$made")"
  tar -C "$SOURCE" --exclude=./.git -cf - . | pct exec "$ctid" -- tar -xpf - -C "$SOURCE"
  for path in "${files[@]}"; do
    pct push "$ctid" "$path" "$path" --perms 0444
    # It reports success also when it could not write the file.
    pct exec "$ctid" -- sha256sum -c <<< "$(sha256sum "$path")"
  done
}

install_romm() {
  local ctid addresses
  install_app romm romm-live-verification installed-probe
  # The installer only starts the services, and the probe asks each of them once.
  ctid=$(describe container romm-live-verification installed-probe | jq -r .nested.ctid)
  addresses=$(pct exec "$ctid" -- hostname -I)
  wait_for_url "http://${addresses%% *}/api/heartbeat"
  describe context romm-live-verification installed-probe
  deliver romm-live-verification installed-probe
}

# The suite's "custom" fixture: version 2.3.3, which the suite updates, with a state
# directory of its own. The suite cannot make it itself here, because its container
# would lack the creation tag that the admission of its browser part asks for. The
# "default" fixture installs version 3, whose settings are not in the config.json that
# the suite reads.
install_globnotes() {
  local suite=maintenance-globnotes-lxc mode=native-app state='/var/lib/globnotes/operator state'
  describe globnotes-neighbours
  install_app globnotes "$suite" "$mode" "GLOBNOTES_INDEX_PATH=$state" var_appversion=v2.3.3 \
    var_lxc_tmpdir=/var/lib/globnotes-bootstrap-tmp INSTALL_NVIDIA_DRIVERS=no
  pct set "$(describe container "$suite" "$mode" | jq -r .nested.ctid)" --onboot 0
  describe globnotes-manifest "$state"
}

# The suite stopped its container and its browser. The probe alone starts neither.
start_globnotes_browser() {
  local manifest=$CONTEXTS/custody/globnotes.json ctid ip home
  ctid=$(jq -r '.fixtures | keys[0]' "$manifest")
  ip=$(jq -r ".fixtures[\"$ctid\"].ip" "$manifest")
  # The path of its socket has to stay below 108 characters.
  home=/var/lib/su-gn-browser
  [[ $(pct status "$ctid") == 'status: running' ]] || pct start "$ctid"
  wait_for_url "http://$ip/_/api/config"
  printf '%s globnotes.home\n' "$ip" >> /etc/hosts
  install -d -o su-gn-browser -g su-gn-browser -m 0700 "$home" "$home/tmp"
  systemd-run --quiet --unit guest-suites-browser --property User=su-gn-browser --property Group=su-gn-browser \
    --property "WorkingDirectory=$home" --setenv "HOME=$home" --setenv "TMPDIR=$home/tmp" \
    /usr/bin/chromium --headless=new --remote-debugging-address=127.0.0.1 --remote-debugging-port=9335 \
    "--user-data-dir=$home/profile" --disable-dev-shm-usage --no-first-run --no-default-browser-check about:blank
  wait_for_url http://127.0.0.1:9335/json/version
}

# ==============================================================================
# One suite
# ==============================================================================

# admitted <--run|--finalize run> <suite> <mode>: tests/run with the suite's context.
admitted() {
  local suite=$2 mode=$3 path tmpdir source action described
  read -ra action <<< "$1"
  described=$(describe context "$suite" "$mode")
  read -r path tmpdir source <<< "$described"
  cd "$source"
  TMPDIR=$tmpdir python3 -B tests/run "${action[@]}" --context "$path" --suite "$suite" --mode "$mode"
}

# GitHub allows an address 60 lookups an hour without a login, and now and then refuses
# connections from a shared runner. Asking how many are left is free. Used up lookups
# come back within the hour; a runner that is refused for ten minutes stays refused.
wait_for_lookups() {
  local left refused=0 end=$((SECONDS + 4500))
  while ((SECONDS < end && refused < 10)); do
    left=$(curl -fsS --max-time 20 https://api.github.com/rate_limit | jq -r .resources.core.remaining) || left=none
    if [[ "$left" =~ ^[0-9]+$ ]] && ((left >= 30)); then return; fi
    if [[ "$left" == none ]]; then refused=$((refused + 1)); else refused=0; fi
    printf 'GitHub lookups left: %s. Waiting for more.\n' "$left"
    sleep 60
  done
  printf 'GitHub gives this runner no lookups. Run the job again to get another one.\n' >&2
  return 1
}

run() {
  # The modes that install something in a container.
  case "$2" in
    live | live-runtime | bundle | nested-install | installed-probe | guard | native-app) wait_for_lookups ;;
  esac
  case "$1/$2" in
    romm-live-verification/installed-probe) install_romm ;;
    maintenance-globnotes-lxc/guard) install_globnotes ;;
    globnotes-browser/installed-probe) start_globnotes_browser ;;
  esac
  admitted --run "$1" "$2"
}

finalize() {
  local name
  name=$(describe pending-run "$1" "$2")
  admitted "--finalize $name" "$1" "$2"
}

# The small files a failed suite left behind, without the cookies of its test logins.
records() {
  local directory=$WORK/runs/$1-$2
  [[ -d "$directory" ]] || directory=$WORK/artifacts
  mkdir -p "$directory"
  cd "$directory"
  find . -type f \( -size -256k -o -name '*.log' \) ! -name '*.cookies' ! -name fixture.json -print0 |
    tar --null -T - -cz --ignore-failed-read
}

"$1" "${@:2}"
