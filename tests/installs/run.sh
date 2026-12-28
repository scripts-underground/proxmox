#!/usr/bin/env bash
# Installs one app from this checkout in a real Debian or Alpine container and proves that
# it works, updates and survives a restart.
#
#     sudo --preserve-env=GITHUB_TOKEN tests/installs/run.sh <app> <evidence-dir>
#
# Only for a throwaway machine: it installs packages and changes the firewall.
#
# The host side of the framework runs unchanged, so the container is created, set up
# and installed the way a Proxmox VE host does it. Proxmox VE itself is the only
# model. Its containers are plain LXC, so the framework's own lxc-attach is the real
# one, and the pve_* functions below stand in for pct, pvesh, pvesm, pveam and
# pveversion. The container is unpacked from Proxmox's own template.
set -Eeuo pipefail

SELF=$(readlink -f "${BASH_SOURCE[0]}")
ROOT=${SELF%/tests/installs/*}
BRIDGE=lxcbr0
CTID=100
CATALOG=/var/lib/pve-manager/apl-info/download.proxmox.com

# ==============================================================================
# Proxmox VE model
# ==============================================================================

not_modelled() {
  printf '%s: not modelled in tests/installs/run.sh: %s\n' "${0##*/}" "$*" >&2
  exit 255
}

pve_storage_path() {
  awk '$1 == "path" { print $2; exit }' /etc/pve/storage.cfg
}

# Prints one value from the container's configuration file.
pve_config_value() {
  sed -n "s/^$2: //p" "/etc/pve/lxc/$1.conf"
}

pve_bridge_address() {
  ip -4 -o addr show dev "$1" | awk '{ sub(/\/.*/, "", $4); print $4; exit }'
}

pve_pveversion() {
  printf 'pve-manager/9.1.2/0000000000000000 (running kernel: %s)\n' "$(uname -r)"
}

pve_pvesh() {
  [[ "$*" == 'get /cluster/nextid' ]] || not_modelled "$*"
  local id=100
  while [[ -e "/etc/pve/lxc/$id.conf" ]]; do id=$((id + 1)); done
  printf '%s\n' "$id"
}

# One directory storage holds templates and container disks, as on a fresh host.
pve_pvesm() {
  local action=${1-} path
  path=$(pve_storage_path)
  case "$action" in
    status)
      printf 'Name Type Status Total Used Available %%\n'
      df -Pk "$path" | awk 'NR == 2 { print "local dir active", $2, $3, $4, $5 }'
      ;;
    list) mkdir -p "$path/template/cache" ;;
    path) printf '%s/template/cache/%s\n' "$path" "${2#local:vztmpl/}" ;;
    *) not_modelled "$*" ;;
  esac
}

pve_catalog_update() {
  mkdir -p "${CATALOG%/*}"
  curl -fsSL --retry 3 https://download.proxmox.com/images/aplinfo-pve-9.dat.gz | gzip -dc > "$CATALOG.new"
  mv -f "$CATALOG.new" "$CATALOG"
}

pve_pveam() {
  local action=${1-} path checksum
  path=$(pve_storage_path)/template/cache
  case "$action" in
    update) pve_catalog_update ;;
    available)
      [[ -s "$CATALOG" ]] || pve_catalog_update
      awk -v RS= '{
        section = location = arch = ""
        for (i = 1; i < NF; i++) {
          if ($i == "Section:") section = $(i + 1)
          if ($i == "Architecture:") arch = $(i + 1)
          if ($i == "Location:") { location = $(i + 1); sub(/.*\//, "", location) }
        }
        if (section == "system") print section, location, arch
      }' "$CATALOG"
      ;;
    list)
      printf 'NAME SIZE\n'
      find "$path" -maxdepth 1 -type f -name '*.tar.*' ! -name '*.part' -printf 'local:vztmpl/%f %s\n' 2> /dev/null || true
      ;;
    download)
      checksum=$(awk -v RS= -v name="system/$3" '{
        location = sum = ""
        for (i = 1; i < NF; i++) {
          if ($i == "Location:") location = $(i + 1)
          if ($i == "sha512sum:") sum = $(i + 1)
        }
        if (location == name) { print sum; exit }
      }' "$CATALOG")
      [[ -n "$checksum" ]] || return 1
      curl -fsSL --retry 3 -o "$path/$3.part" "https://download.proxmox.com/images/system/$3"
      printf '%s  %s\n' "$checksum" "$path/$3.part" | sha512sum -c --quiet
      mv -f "$path/$3.part" "$path/$3"
      ;;
    *) not_modelled "$*" ;;
  esac
}

# Writes a file of an unprivileged container from outside: stdin to <root><path>.
guest_file() {
  install -D -o 100000 -g 100000 -m 0644 /dev/stdin "$1$2"
}

# The files Proxmox VE writes into a new container.
pve_setup_guest() {
  local root=$1 hostname=$2 nameserver=$3
  rm -f "$root/etc/machine-id"
  guest_file "$root" /etc/hostname <<< "$hostname"
  guest_file "$root" /etc/resolv.conf <<< "nameserver $nameserver"
  guest_file "$root" /etc/hosts << EOF
127.0.0.1 localhost.localnet localhost
::1 localhost.localnet localhost
127.0.1.1 $hostname
EOF
  guest_file "$root" /etc/network/interfaces << EOF
auto lo
iface lo inet loopback
iface lo inet6 loopback

auto eth0
iface eth0 inet dhcp
EOF
  [[ -d "$root/etc/systemd" ]] || return 0
  guest_file "$root" /etc/systemd/system-preset/00-pve.preset << EOF
enable container-getty@.service
disable getty@.service
disable sys-kernel-config.mount
disable sys-kernel-debug.mount
disable systemd-networkd.service
EOF
}

# A container disk is a sparse ext4 image, so the app gets the disk size it asked
# for and df shows it. The template is unpacked with the container's own user IDs.
pve_pct_create() {
  local id=$1 template=$2 config=/etc/pve/lxc/$1.conf root=/var/lib/lxc/$1/rootfs
  local storage rootfs image bridge ostype=debian unpack=(zstd -dc)
  [[ "$template" != */alpine-* ]] || ostype=alpine
  [[ "$template" != *.xz ]] || unpack=(xz -dc)
  shift 2
  storage=$(pve_storage_path)
  mkdir -p "${config%/*}" "$root" "$storage/images/$id"
  # The container's root user has to reach its own disk.
  chmod 0755 /var/lib/lxc "/var/lib/lxc/$id"
  {
    printf 'arch: amd64\nostype: %s\nswap: 512\n' "$ostype"
    while (($#)); do
      if [[ "$1" == -rootfs ]]; then
        rootfs=$2
      else
        printf '%s: %s\n' "${1##*-}" "$2"
      fi
      shift 2
    done
    printf 'rootfs: local:%s/vm-%s-disk-0.raw,size=%sG\n' "$id" "$id" "${rootfs#*:}"
  } > "$config.new"
  mv "$config.new" "$config"
  [[ "$(pve_config_value "$id" unprivileged)" == 1 ]] || not_modelled 'privileged containers'
  [[ "$(pve_config_value "$id" net0)" == *,ip=dhcp* ]] || not_modelled 'static addresses'

  image=$storage/images/$id/vm-$id-disk-0.raw
  truncate -s "${rootfs#*:}G" "$image"
  mkfs.ext4 -q -E root_owner=100000:100000 "$image"
  mount -o loop "$image" "$root"
  "${unpack[@]}" "$storage/template/cache/${template#local:vztmpl/}" |
    lxc-usernsexec -m u:0:100000:65536 -m g:0:100000:65536 -- \
      tar xpf - --sparse --numeric-owner --acls --xattrs '--xattrs-include=user.*' \
      --xattrs-include=security.capability --warning=no-xattr-write \
      -C "$root" --skip-old-files --anchored --exclude './dev/*'
  bridge=$(pve_lxc_bridge "$id")
  pve_setup_guest "$root" "$(pve_config_value "$id" hostname)" "$(pve_bridge_address "$bridge")"
}

pve_lxc_bridge() {
  pve_config_value "$1" net0 | tr ',' '\n' | sed -n 's/^bridge=//p'
}

# Turns the Proxmox VE configuration into the LXC one, as pct start does.
pve_lxc_config() {
  local id=$1 cores memory swap halt=SIGRTMIN+3
  # Alpine's init is not systemd.
  [[ ! -e "/var/lib/lxc/$id/rootfs/etc/alpine-release" ]] || halt=SIGUSR1
  cores=$(pve_config_value "$id" cores)
  memory=$(pve_config_value "$id" memory)
  swap=$(pve_config_value "$id" swap)
  # A runner can have fewer cores than the app asks for.
  if ((cores > $(nproc))); then cores=$(nproc); fi
  printf 'lxc.include = /usr/share/lxc/config/common.conf\nlxc.include = /usr/share/lxc/config/userns.conf\n'
  if [[ "$(pve_config_value "$id" features)" == *nesting=1* ]]; then
    printf 'lxc.include = /usr/share/lxc/config/nesting.conf\n'
  fi
  # Proxmox VE generates an AppArmor profile that allows nesting. Ubuntu's LXC cannot
  # be relied on to build the same one, so the container runs without a profile.
  cat << EOF
lxc.apparmor.profile = unconfined
lxc.arch = $(pve_config_value "$id" arch)
lxc.uts.name = $(pve_config_value "$id" hostname)
lxc.rootfs.path = dir:/var/lib/lxc/$id/rootfs
lxc.idmap = u 0 100000 65536
lxc.idmap = g 0 100000 65536
lxc.mount.auto = sys:mixed
lxc.tty.max = 2
lxc.environment = TERM=linux
lxc.signal.halt = $halt
lxc.net.0.type = veth
lxc.net.0.link = $(pve_lxc_bridge "$id")
lxc.net.0.name = eth0
lxc.net.0.flags = up
lxc.net.0.hwaddr = bc:24:11:00:01:00
lxc.cgroup2.cpuset.cpus = 0-$((cores - 1))
lxc.cgroup2.memory.max = $((memory * 1024 * 1024))
lxc.cgroup2.memory.high = $((memory * 1024 * 1016))
lxc.cgroup2.memory.swap.max = $((swap * 1024 * 1024))
EOF
}

pve_pct_start() {
  pve_lxc_config "$1" > "/var/lib/lxc/$1/config"
  # The container must not hold on to the caller's output pipe.
  lxc-start -n "$1" -d -l INFO -o "/var/log/lxc-$1.log" < /dev/null > /dev/null 2>&1
  lxc-wait -n "$1" -s RUNNING -t 60
}

pve_pct_status() {
  if [[ ! -e "/etc/pve/lxc/$1.conf" ]]; then
    printf "Configuration file 'nodes/runner/lxc/%s.conf' does not exist\n" "$1" >&2
    return 2
  fi
  if [[ "$(lxc-info -n "$1" -sH)" == RUNNING ]]; then
    printf 'status: running\n'
  else
    printf 'status: stopped\n'
  fi
}

pve_pct_list() {
  local config id
  printf 'VMID Status Lock Name\n'
  for config in /etc/pve/lxc/*.conf; do
    [[ -e "$config" ]] || continue
    id=${config##*/}
    id=${id%.conf}
    printf '%s %s %s\n' "$id" "$(pve_pct_status "$id" | cut -d' ' -f2)" "$(pve_config_value "$id" hostname)"
  done
}

pve_pct_pull() {
  lxc-attach -n "$1" -- cat -- "$2" < /dev/null > "$3.part" || {
    rm -f "$3.part"
    return 1
  }
  mv -f "$3.part" "$3"
}

pve_pct() {
  local action=${1-} id=${2-}
  (($# >= 1)) || not_modelled 'pct without a command'
  shift
  case "$action" in
    create) pve_pct_create "$@" ;;
    start) pve_pct_start "$id" ;;
    stop) lxc-stop -n "$id" -k ;;
    reboot)
      lxc-stop -n "$id" -t 120
      pve_pct_start "$id"
      ;;
    status) pve_pct_status "$id" ;;
    list) pve_pct_list ;;
    config) cat "/etc/pve/lxc/$id.conf" ;;
    # The disk stays mounted while the container exists; only the message matters.
    mount) printf "mounted CT %s in '/var/lib/lxc/%s/rootfs'\n" "$id" "$id" ;;
    unmount) ;;
    set) [[ "${2-}" == -description ]] || not_modelled "set $*" ;;
    push)
      (($# == 3)) || not_modelled "push $*"
      # shellcheck disable=SC2016  # expanded by the container's shell
      lxc-attach -n "$id" -- /bin/sh -c 'cat > "$1"' _ "$3" < "$2"
      ;;
    pull)
      (($# == 3)) || not_modelled "pull $*"
      pve_pct_pull "$@"
      ;;
    exec)
      shift
      [[ "${1-}" != -- ]] || shift
      # pct keeps the caller's environment too.
      exec lxc-attach -n "$id" --keep-env -- "$@"
      ;;
    *) not_modelled "$action $*" ;;
  esac
}

# ==============================================================================
# Host preparation
# ==============================================================================

# The framework asks dpkg for these two packages.
install_pve_package_records() {
  local package stage
  for package in pve-container lxc-pve; do
    stage=$(mktemp -d)
    mkdir "$stage/DEBIAN"
    cat > "$stage/DEBIAN/control" << EOF
Package: $package
Version: 6.0.0
Architecture: all
Maintainer: Install test <test@example.invalid>
Description: Empty stand-in for the Proxmox VE package
EOF
    dpkg-deb --build "$stage" "$stage.deb" > /dev/null
    dpkg -i "$stage.deb" > /dev/null
    rm -rf "$stage" "$stage.deb"
  done
}

configure_storage() {
  local path=/var/lib/vz
  # Some runners have most of their free space on a second disk.
  if mountpoint -q /mnt && (($(df -k --output=avail /mnt | tail -n 1) > $(df -k --output=avail /var/lib | tail -n 1))); then
    path=/mnt/vz
  fi
  mkdir -p /etc/pve/lxc "$path"
  printf 'dir: local\n\tpath %s\n\tcontent rootdir,vztmpl\n' "$path" > /etc/pve/storage.cfg
}

configure_network() {
  printf 'USE_LXC_BRIDGE="true"\nLXC_DHCP_PING="false"\n' > /etc/default/lxc-net
  systemctl restart lxc-net
  # Docker sets the FORWARD policy to DROP, which cuts off every other bridge.
  iptables -I FORWARD -i "$BRIDGE" -j ACCEPT
  iptables -I FORWARD -o "$BRIDGE" -j ACCEPT
  # GitHub's network drops ping, and the framework takes that for no internet. The
  # host answers instead; DNS and every download still use the real network.
  iptables -t nat -I PREROUTING -i "$BRIDGE" -p icmp -j REDIRECT
  # DHCP answers from this host carry unfinished checksums some clients refuse.
  iptables -t mangle -A POSTROUTING -o "$BRIDGE" -p udp --dport 68 -j CHECKSUM --checksum-fill ||
    echo 'No checksum rule on this kernel; the DHCP client has to cope.'
}

prepare_host() {
  # GitHub's machines point this at the runner's home, and it reaches the container.
  unset XDG_CONFIG_HOME
  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
    lxc lxcfs uidmap dnsmasq-base nftables iptables zstd jq > /dev/null
  # Ubuntu's own limits on user namespaces; a Proxmox VE host has neither.
  sysctl -q -w kernel.apparmor_restrict_unprivileged_userns=0 || true
  apparmor_parser -R /etc/apparmor.d/usr.bin.lxc-start 2> /dev/null || true
  systemctl start lxcfs
  install_pve_package_records
  configure_storage
  configure_network

  SHIMS=$(mktemp -d)
  local command
  for command in pct pvesh pvesm pveam pveversion; do ln -s "$SELF" "$SHIMS/$command"; done
  export PATH="$SHIMS:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
}

# The merge commit of a pull request is not reliably available from
# raw.githubusercontent.com, so host and container both download from this checkout.
serve_checkout() {
  local address
  address=$(pve_bridge_address "$BRIDGE")
  REPO_BASE=http://$address:8000
  python3 -m http.server 8000 --bind "$address" --directory "$ROOT" > "$EVIDENCE/file-server.log" 2>&1 &
  SERVER_PID=$!
  wait_for 'the local file server answers' 60 curl -fsS -o /dev/null "$REPO_BASE/misc/build.func"
}

# ==============================================================================
# Checks
# ==============================================================================

step() {
  printf '\n=== %s\n' "$*"
}

fail() {
  printf '::error title=%s install::%s\n' "$APP_NAME" "$*"
  exit 1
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

guest() {
  pct exec "$CTID" -- "$@" < /dev/null
}

# fetch <path> [curl options]: prints the answer; an HTTP error is a failure.
fetch() {
  local path=$1
  shift
  curl -fsSL --max-time 60 "$@" "$BASE$path"
}

is_alpine() {
  guest test -e /etc/alpine-release
}

unit_active() {
  if is_alpine; then guest rc-service "$1" status; else guest systemctl is-active --quiet "$1"; fi
}

# is-active with several units succeeds when only one of them is active.
units_active() {
  local unit
  for unit in "${UNITS[@]}"; do
    unit_active "$unit" || return 1
  done
}

check_no_restarts() {
  local unit restarts
  # OpenRC does not restart a service that ended, so it would not be active.
  if is_alpine; then return; fi
  for unit in "${UNITS[@]}"; do
    restarts=$(guest systemctl show -p NRestarts --value "$unit")
    [[ "$restarts" == 0 ]] || fail "$unit.service had to be restarted $restarts time(s)"
  done
  printf 'ok: no service was restarted\n'
}

guest_address() {
  guest ip -4 -o addr show dev eth0 | awk '{ sub(/\/.*/, "", $4); print $4; exit }'
}

has_address() {
  [[ -n "$(guest_address)" ]]
}

check_working() {
  wait_for "the services run $1" 600 units_active
  wait_for "the app answers $1" 600 app_serves
}

check_kept() {
  app_kept || fail "What the user stored is gone or unreadable $1"
  printf 'ok: the stored data is there %s\n' "$1"
}

# The command from the website, with the framework's own settings for an unattended
# default install. dev_mode=keep leaves a failed container in place for the logs.
install_app() {
  local address output urls
  step "Install $APP_NAME"
  REPO_BASE=$REPO_BASE mode=default dev_mode=keep var_brg=$BRIDGE LANG=en_US.UTF-8 \
    bash -c "$(curl -fsSL "$REPO_BASE/scripts/lxc/$APP_NAME.sh")" < /dev/null 2>&1 |
    tee "$EVIDENCE/install-output.log" || fail 'The install command failed'

  # The test says so when the app has nothing to connect to.
  if [[ -n "${NO_ADDRESS:-}" ]]; then
    BASE=
    return
  fi

  address=$(guest_address)
  output=$(sed 's/\x1b\[[0-9;]*m//g' "$EVIDENCE/install-output.log")
  # Apps without a web page print only their address and port.
  urls=$(grep -oE "http://${address//./\\.}(:[0-9]+)?" <<< "$output") ||
    urls=$(grep -oE "${address//./\\.}:[0-9]+" <<< "$output") ||
    fail 'The install command did not print an address'
  BASE=http://${urls%%$'\n'*}
  BASE=${BASE/http:\/\/http:/http:}
  printf 'Advertised URL: %s\n' "$BASE"
}

# run_update <expected message> [update options]
run_update() {
  local expected=$1 log
  shift
  log=$EVIDENCE/update${1:-}.log
  guest update "$@" 2>&1 | tee "$log" || fail "update $* failed"
  grep -qF "$expected" "$log" || fail "update $* did not report: $expected"
}

restart_container() {
  local port=${BASE#http://}
  port=${port#"${port%%:*}"}
  pct reboot "$CTID"
  wait_for 'the container has an address again' 300 has_address
  BASE=http://$(guest_address)$port
}

# ==============================================================================
# Evidence
# ==============================================================================

collect_evidence() {
  local unit
  dmesg | tail -n 200 > "$EVIDENCE/host-kernel.log" || true
  cp "/var/log/lxc-$CTID.log" "$EVIDENCE/lxc.log" || true
  [[ "$(pct status "$CTID")" == 'status: running' ]] || return 0
  # shellcheck disable=SC2016  # expanded by the container's shell
  guest sh -c 'for f in /root/.install-*.log /tmp/build-*.log /var/log/*.log; do [ ! -f "$f" ] || { echo "== $f"; cat "$f"; }; done' > "$EVIDENCE/install.log" || true
  guest journalctl --no-pager > "$EVIDENCE/journal.log" || true
  for unit in "${UNITS[@]}"; do
    guest systemctl status --no-pager --full -n 0 "$unit" || true
  done > "$EVIDENCE/units.log"
}

show_evidence() {
  local name
  for name in lxc install units journal; do
    [[ -s "$EVIDENCE/$name.log" ]] || continue
    printf '::group::Last lines of %s.log\n' "$name"
    tail -n 150 "$EVIDENCE/$name.log"
    printf '::endgroup::\n'
  done
}

finish() {
  local status=$?
  trap - EXIT ERR
  set +e
  if ((status != 0)); then
    collect_evidence 2> /dev/null
    show_evidence
  fi
  [[ -z "${SERVER_PID:-}" ]] || kill "$SERVER_PID"
  # The upload step does not run as root.
  chmod -R a+rX "$EVIDENCE"
  exit "$status"
}

main() {
  if [[ $# != 2 || ! -f "$ROOT/tests/installs/$1.sh" || "$1" == run ]]; then
    printf 'usage: %s <app> <evidence-dir>\n' "$0" >&2
    exit 64
  fi
  [[ $EUID == 0 ]] || {
    printf 'This needs root on a throwaway machine.\n' >&2
    exit 77
  }
  APP_NAME=$1 EVIDENCE=$2
  mkdir -p "$EVIDENCE"
  trap finish EXIT
  trap 'printf "Failed at line %s: %s\n" "$LINENO" "$BASH_COMMAND" >&2' ERR
  # Defines UNITS, app_serves, app_create and app_kept. NO_UPDATE_MESSAGE is what the
  # update prints for an app without a release check; NO_ADDRESS=1 is for an app that
  # only works in the background. app_interrupted is optional: it leaves the app as a
  # failed update did, for the forced update to recover. app_last is optional too: a
  # check at the end that may change the installation.
  # shellcheck source=/dev/null
  source "$ROOT/tests/installs/$APP_NAME.sh"

  step 'Prepare the host'
  prepare_host
  serve_checkout

  install_app
  check_working 'after the install'
  check_no_restarts

  step 'Use the app'
  app_create || fail 'The app did not store what the user sent'
  check_kept 'after storing it'

  step 'Update when there is nothing newer'
  run_update "${NO_UPDATE_MESSAGE:-No update available}"
  check_working 'after the update command'
  check_kept 'after the update command'

  # Only updates that compare releases can be up to date, and then be forced.
  if [[ -z "${NO_UPDATE_MESSAGE:-}" ]]; then
    step 'Update by force'
    # What an update that stopped halfway left behind, for an app that has to recover.
    if declare -F app_interrupted > /dev/null; then app_interrupted; fi
    run_update 'Updated successfully' --clean
    check_working 'after the forced update'
    check_kept 'after the forced update'
  fi

  step 'Restart the container'
  restart_container
  check_working 'after the restart'
  check_kept 'after the restart'

  if declare -F app_last > /dev/null; then
    step 'Check the special case of this app'
    app_last || fail 'The special case of this app went wrong'
  fi

  step "$APP_NAME passed"
}

case "${0##*/}" in
  pct | pvesh | pvesm | pveam | pveversion)
    # Commands run in directories only the caller can enter.
    [[ "${0##*/}" == pct && "${1-}" =~ ^(push|pull)$ ]] || cd /
    "pve_${0##*/}" "$@"
    ;;
  *) main "$@" ;;
esac
