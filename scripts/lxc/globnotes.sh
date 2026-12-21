#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2026 scripts-underground.org
# Author: Alex Indigo (alexindigo)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://github.com/alexindigo/globnotes

# shellcheck disable=SC2034
APP="Globnotes"
var_tags="${var_tags:-notes;markdown}"
var_cpu="${var_cpu:-2}"
var_ram="${var_ram:-2048}"
var_disk="${var_disk:-8}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"
var_lxc_globnotes_index_path="${var_lxc_globnotes_index_path:-${GLOBNOTES_INDEX_PATH:-}}"
var_lxc_globnotes_metadata_path="${var_lxc_globnotes_metadata_path:-}"
# Host install input survives cold transport, but is not an update policy.
var_lxc_globnotes_initial_release="${var_lxc_globnotes_initial_release:-${var_appversion:-latest}}"

# The bundle transports the selected hook and var_lxc_* values, not sibling
# functions. Both cold roles load this literal recipe from the same source.
var_lxc_globnotes_recipe=$(
  cat << 'GN_RECIPE'
  gn_version_pattern='^v?([23])\.(0|[1-9][0-9]*)(\.(0|[1-9][0-9]*))?$'
  gn_version_major() {
    [[ "$1" =~ $gn_version_pattern ]] || return 65
    printf '%s\n' "${BASH_REMATCH[1]}"
  }
  gn_require_major() {
    local actual
    actual=$(gn_version_major "$1") || return $?
    [[ "$actual" == "$2" ]] || return 65
  }
  gn_v3_layout() {
    local version
    version=$(< "$1") || return $?
    [[ "$version" != v* ]] && gn_require_major "$version" 3 || return 65
    case "$version" in
      3.0 | 3.0.*) printf 'legacy\n' ;;
      *) printf 'multi\n' ;;
    esac
  }
  gn_installed_version() {
    local version_file=$1 marker_file=$2 revision_file=$3 version
    [[ -f "$version_file" && -r "$version_file" && -f "$marker_file" && -r "$marker_file" ]] || return 65
    version=$(< "$version_file") || return $?
    [[ "$version" != v* && "$version" == "$(< "$marker_file")" ]] || return 65
    gn_version_major "$version" > /dev/null || return $?
    [[ -f "$revision_file" && $(< "$revision_file") =~ ^GLOBNOTES_REVISION=\"[0-9a-f]{40}\"$ ]] || return 65
    printf '%s\n' "$version"
  }
  gn_config_contract() {
    case "$1" in
      2)
        gn_notes_key=GLOBNOTES_PATH
        gn_state_key=GLOBNOTES_INDEX_PATH
        gn_host_key=GLOBNOTES_HOST
        gn_port_key=GLOBNOTES_PORT
        gn_health_path=''
        gn_cache_entries=(server/main.ts)
        ;;
      3)
        gn_notes_key=GLOBNOTES_GLOBNOTES_PATH
        gn_state_key=GLOBNOTES__METADATA_PATH
        gn_host_key=GLOBNOTES__SERVER_HOST
        gn_port_key=GLOBNOTES__SERVER_PORT
        gn_health_path=/_/api/health
        gn_cache_entries=(server/main.ts server/config/cli.ts server/auth/cli.ts)
        ;;
      *) msg_error 'This recipe does not support this Globnotes configuration major'; return 65 ;;
    esac
  }
  gn_install_state() {
    local index_path=$3 metadata_path=$4
    case "$1" in
      2) gn_path "${index_path:-$2/.globnotes}" ;;
      3) gn_path "${metadata_path:-/var/lib/globnotes/state}" ;;
      *) return 65 ;;
    esac
  }
  gn_install_env() {
    local layout=$1 index_path=$2
    gn_env_line "$gn_host_key" 0.0.0.0 || return $?
    gn_env_line "$gn_port_key" 80 || return $?
    gn_env_line "$gn_notes_key" "$notes" || return $?
    gn_env_line DENO_DIR "$cache" || return $?
    gn_env_line TMPDIR /var/lib/globnotes/tmp || return $?
    gn_env_line HOME /var/lib/globnotes || return $?
    if [[ "$layout" == 3 || -n "$index_path" ]]; then
      gn_env_line "$gn_state_key" "$state" || return $?
    fi
  }
  gn_path() {
    local LC_ALL=C
    [[ "$1" == /* && "$1" != *[[:cntrl:]]* ]] || return 65
    printf '%s' "$1" | iconv -f UTF-8 -t UTF-8 > /dev/null || return 65
    realpath -m -- "$1"
  }
  gn_separate() {
    [[ "$1" != "$2" && "$1" != "$2/"* && "$2" != "$1/"* ]]
  }
  gn_fixed_roots=(/opt/globnotes /opt/globnotes-builds /etc/globnotes /var/lib/globnotes/tmp)
  gn_cache_root() {
    local fixed
    [[ "$1" != / ]] || return 65
    for fixed in "${gn_fixed_roots[@]}"; do gn_separate "$1" "$fixed" || return 65; done
  }
  gn_roots() {
    local layout=$1 notes=$2 state=$3 cache=$4 fixed
    [[ "$notes" != / && "$state" != / ]] && gn_cache_root "$cache" || return 65
    gn_separate "$notes" "$cache" && gn_separate "$state" "$cache" || return 65
    if [[ "$layout" != 2 || "$state" != "$notes/.globnotes" ]]; then gn_separate "$notes" "$state" || return 65; fi
    for fixed in "${gn_fixed_roots[@]}"; do
      gn_separate "$notes" "$fixed" && gn_separate "$state" "$fixed" || return 65
    done
    for fixed in "$notes" "$state"; do
      [[ "$fixed" != "$cache.candidate."* && "$fixed" != "$cache.retired."* ]] || return 65
    done
  }
  gn_v3_roots() {
    gn_roots 3 "$1" "$2" "$4" && gn_roots 3 "$1" "$3" "$4" && gn_separate "$2" "$3" || return 65
  }
  gn_v3_install_roots() {
    local vault instance
    vault=$(gn_path "$2/globnotes") && instance=$(gn_path "$2/_") || return 65
    [[ "$vault" == "$2/globnotes" && "$instance" == "$2/_" ]] || return 65
    gn_v3_roots "$1" "$vault" "$instance" "$3"
  }
  gn_launch_word_pattern="'([^']|'\\\\'')*'"
  gn_launch_apostrophe="'\\''"
  gn_parse_launch() {
    # Tagged --shell output is a wire format, not shell input. Accept only
    # single-quoted records and the tag's literal apostrophe escape sequence.
    local LC_ALL=C file=$1 line='' key value size
    local quote_pattern="^${gn_launch_word_pattern}\$"
    local -n result=$2
    local -A decoded=()
    size=$(stat -c %s -- "$file") || return $?
    ((size <= 65536)) || return 65
    # Bash read silently discards NUL bytes. Detect them before reading lines.
    cmp -s -- "$file" <(tr -d '\000' < "$file") || return 65
    while IFS= read -r line; do
      key=${line%%=*}
      case "$key" in
        LAUNCH_NOTES | LAUNCH_VAULT_METADATA | LAUNCH_INSTANCE_METADATA | LAUNCH_HOST | LAUNCH_PORT | LAUNCH_PREFIX | LAUNCH_HEALTH_HOST | LAUNCH_BASE | LAUNCH_VAULT_METADATA_DIRS) ;;
        *) return 65 ;;
      esac
      [[ -z "${decoded[$key]+present}" && "$line" != *[[:cntrl:]]* ]] || return 65
      value=${line#*=}
      [[ "$value" =~ $quote_pattern ]] || return 65
      value=${value:1:${#value}-2}
      decoded[$key]=${value//"$gn_launch_apostrophe"/\'}
    done < "$file"
    [[ -z "$line" ]] || return 65
    for key in LAUNCH_NOTES LAUNCH_INSTANCE_METADATA LAUNCH_HOST LAUNCH_PORT LAUNCH_PREFIX LAUNCH_HEALTH_HOST; do
      [[ -v "decoded[$key]" ]] || return 65
    done
    case ${#decoded[@]} in
      7) [[ -v 'decoded[LAUNCH_VAULT_METADATA]' ]] || return 65 ;;
      8) [[ -v 'decoded[LAUNCH_BASE]' && -v 'decoded[LAUNCH_VAULT_METADATA_DIRS]' ]] || return 65 ;;
      *) return 65 ;;
    esac
    result=()
    for key in "${!decoded[@]}"; do result[$key]=${decoded[$key]}; done
  }
  gn_read_cache() {
    local file=$1 size value extra=''
    size=$(stat -c %s -- "$file") || return $?
    ((size <= 4096)) || return 65
    {
      IFS= read -r -d '' value || return 65
      if IFS= read -r -d '' extra || [[ -n "$extra" ]]; then return 65; fi
    } < "$file"
    gn_path "$value"
  }
  gn_v3_projection_command() {
    local -n command_out=$1
    command_out=(/opt/globnotes/runtime/deno run --cached-only
      --lock=/opt/globnotes/runtime/dependency-lock/deno.lock --allow-read --allow-env server/config/cli.ts --shell)
  }
  gn_v31_cache_separate() {
    local LC_ALL=C cache_path=$1 notes_path=$2 instance_path=$3 list=$4 word path
    local word_pattern="^(${gn_launch_word_pattern})( |\$)"
    for path in "$notes_path" "$instance_path"; do
      [[ -n "$path" ]] || continue
      path=$(gn_path "$path") || return 65
      gn_cache_root "$path" && gn_separate "$cache_path" "$path" || return 65
    done
    # The upstream emitter joins individually quoted paths with one space.
    while [[ -n "$list" ]]; do
      [[ "$list" =~ $word_pattern ]] || return 65
      word=${BASH_REMATCH[1]}
      path=${word:1:${#word}-2}
      path=$(gn_path "${path//"$gn_launch_apostrophe"/\'}") || return 65
      gn_cache_root "$path" && gn_separate "$cache_path" "$path" || return 65
      [[ "$list" != "$word" ]] || return 0
      list=${list:${#word}+1}
      [[ -n "$list" ]] || return 65
    done
  }
  gn_v3_paths() {
    local -A launch=()
    gn_parse_launch "$1" launch || return $?
    if [[ "$2" == legacy ]]; then
      [[ -v 'launch[LAUNCH_VAULT_METADATA]' ]] || return 65
      notes=$(gn_path "${launch[LAUNCH_NOTES]}") || return $?
      state=$(gn_path "${launch[LAUNCH_VAULT_METADATA]}") || return $?
      instance_state=$(gn_path "${launch[LAUNCH_INSTANCE_METADATA]}") || return $?
      gn_v3_roots "$notes" "$state" "$instance_state" "$cache" || return $?
    else
      [[ -v 'launch[LAUNCH_BASE]' ]] || return 65
      # Only the update probe passes the cache it plans to replace.
      if [[ -n "${3:-}" ]]; then
        gn_v31_cache_separate "$3" "${launch[LAUNCH_NOTES]}" "${launch[LAUNCH_INSTANCE_METADATA]}" \
          "${launch[LAUNCH_VAULT_METADATA_DIRS]}" || return $?
      fi
    fi
    host=${launch[LAUNCH_HOST]} port=${launch[LAUNCH_PORT]} prefix=${launch[LAUNCH_PREFIX]} health_host=${launch[LAUNCH_HEALTH_HOST]}
  }
  gn_v3_root_digest() {
    local sum
    sum=$(printf '%s\0' "$1" "$2" "$3" "$4" | sha256sum) || return $?
    printf '%s\n' "${sum%% *}"
  }
  gn_v3_startup_digest() (
    set -o pipefail
    umask 077
    local projection layout notes state instance_state cache host port prefix health_host
    local -a projection_command
    layout=$(gn_v3_layout /opt/globnotes/VERSION) || return $?
    gn_v3_projection_command projection_command
    projection=$(mktemp /var/lib/globnotes/tmp/launch.XXXXXX) || return $?
    trap 'rm -f -- "$projection"' EXIT
    timeout --kill-after=2 30 "${projection_command[@]}" 2> /dev/null < /dev/null |
      head -c 65537 > "$projection" || return 65
    if [[ "$layout" == legacy ]]; then cache=$(gn_path "${DENO_DIR:-}") || return $?; fi
    gn_v3_paths "$projection" "$layout" || return $?
    if [[ "$layout" == legacy ]]; then gn_v3_root_digest "$notes" "$state" "$instance_state" "$cache"; fi
  )
  gn_v3_start() {
    # Bash and Deno share the MainPID. On 3.0 only the exec'd Deno should
    # carry the legacy startup root record; never inherit it from the unit.
    unset SU_GLOBNOTES_ROOTS_SHA256
    local digest
    digest=$(gn_v3_startup_digest) || {
      printf '%s\n' 'Cannot validate Globnotes v3 startup configuration. Check the service configuration and installed runtime.' >&2
      return 65
    }
    if [[ -n "$digest" ]]; then export SU_GLOBNOTES_ROOTS_SHA256=$digest; fi
    exec "$@"
  }
  gn_write_v3_launcher() {
    {
      printf '#!/bin/bash -p\nset -euo pipefail\n'
      declare -p gn_version_pattern gn_fixed_roots gn_launch_word_pattern gn_launch_apostrophe
      declare -f gn_version_major gn_require_major gn_v3_layout gn_path gn_separate gn_cache_root gn_roots gn_v3_roots gn_parse_launch \
        gn_v3_projection_command gn_v31_cache_separate gn_v3_paths gn_v3_root_digest gn_v3_startup_digest gn_v3_start
      printf 'gn_v3_start "$@"\n'
    } > "$1" && chmod 755 -- "$1"
  }
  gn_v3_read_root_digest() {
    local record digest='' seen=0
    while IFS= read -r -d '' record; do
      [[ "$record" == SU_GLOBNOTES_ROOTS_SHA256=* ]] || continue
      [[ "$seen" == 0 ]] || return 65
      digest=${record#*=}
      seen=1
    done < "$1"
    [[ "$digest" =~ ^[0-9a-f]{64}$ ]] || return 65
    printf '%s\n' "$digest"
  }
  gn_v3_probe() (
    umask 077
    set -o pipefail
    local dest=$1 limit=$2 properties
    local -a context
    shift 2
    properties=$(gn_service_context) || return $?
    mapfile -t context <<< "$properties"
    timeout --kill-after=2 45 systemd-run --quiet --wait --pipe --collect \
      --property=Type=exec --property=RuntimeMaxSec=30 --property=TimeoutStartSec=5 --property=TimeoutStopSec=2 \
      --property=NoNewPrivileges=true "${context[@]/#/--property=}" -- "$@" 2> /dev/null < /dev/null |
      head -c "$limit" > "$dest"
  )
  gn_v3_config() {
    local -a projection_command
    gn_v3_projection_command projection_command
    gn_v3_probe "$stage/launch" 65537 "${projection_command[@]}" || return 65
    gn_v3_probe "$stage/cache.env0" 4097 /usr/bin/printenv --null DENO_DIR || return 65
    cache=$(gn_read_cache "$stage/cache.env0") || return $?
    gn_cache_root "$cache" || return $?
    gn_v3_paths "$stage/launch" "$1" "$cache"
  }
  gn_service_context() {
    # The stock unit is the source of truth, including env file order. Read
    # only its literal context properties, never the env files or a live unit.
    gn_unit 3 | grep -E '^(User|Group|WorkingDirectory|EnvironmentFile)='
  }
  gn_unit() {
    local launcher=''
    if [[ "$1" == 3 ]]; then launcher='/opt/globnotes/runtime/launch '; fi
    cat << UNIT
[Unit]
Description=Globnotes native Deno notes server
After=network.target

[Service]
Type=exec
User=globnotes
Group=globnotes
WorkingDirectory=/opt/globnotes
EnvironmentFile=/etc/globnotes/env
EnvironmentFile=/opt/globnotes/runtime/release.env
ExecStart=${launcher}/opt/globnotes/runtime/deno run --unstable-worker-options --cached-only --lock=/opt/globnotes/runtime/dependency-lock/deno.lock --allow-net --allow-read --allow-write --allow-env server/main.ts
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=true
KillMode=control-group
TimeoutStopSec=60
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
UNIT
  }
  gn_v3_stock_unit() {
    local fragment dropins reload
    fragment=$(systemctl show globnotes.service --property=FragmentPath --value) &&
      dropins=$(systemctl show globnotes.service --property=DropInPaths --value) &&
      reload=$(systemctl show globnotes.service --property=NeedDaemonReload --value) || return $?
    [[ "$fragment" == /etc/systemd/system/globnotes.service && -z "$dropins" && "$reload" == no ]] &&
      cmp -s -- "$fragment" <(gn_unit 3)
  }
  gn_stopped() {
    local active pid group tasks
    active=$(systemctl show globnotes.service --property=ActiveState --value) || return $?
    pid=$(systemctl show globnotes.service --property=MainPID --value) || return $?
    group=$(systemctl show globnotes.service --property=ControlGroup --value) || return $?
    [[ "$active" == inactive || "$active" == failed ]] && [[ "$pid" == 0 ]] || return 75
    # A nonempty group can retain writers even when the unit has no MainPID.
    [[ -n "$group" ]] || return 0
    [[ "$group" == /* && "$group" != *..* ]] || return 65
    if [[ -e "/sys/fs/cgroup$group/cgroup.procs" ]]; then
      tasks=$(< "/sys/fs/cgroup$group/cgroup.procs") || return $?
      [[ -z "$tasks" ]] || return 75
    fi
  }
  gn_offline_input() {
    # Admit only the tagged argv shapes. The CLI owns validation of account
    # names and password contents. Never print a rejected argument.
    local input login=0 vault=0 password=0
    case "${1:-}:${2:-}" in
      account:create | account:reset-password) input=password ;;
      account:disable-totp) input=none ;;
      vault:grant-admin) input=vault ;;
      *) return 65 ;;
    esac
    shift 2
    while (($#)); do
      case "$1" in
        --login)
          [[ "$login" == 0 && -n "${2:-}" ]] || return 65
          login=1
          shift 2 ;;
        --vault)
          [[ "$input" == vault && "$vault" == 0 && "${2:-}" == globnotes ]] || return 65
          vault=1
          shift 2 ;;
        --password-stdin)
          [[ "$input" == password && "$password" == 0 ]] || return 65
          password=1
          shift ;;
        *) return 65 ;;
      esac
    done
    [[ "$login" == 1 ]] || return 65
    case "$input" in
      password) [[ "$password" == 1 ]] || return 65 ;;
      vault) [[ "$vault" == 1 ]] || return 65 ;;
    esac
    printf '%s\n' "$input"
  }
  gn_offline_main() {
    local input properties
    local -a context command_line
    if ((EUID != 0)); then
      printf '%s\n' 'Run globnotes-offline as root inside the container.' >&2
      return 77
    fi
    input=$(gn_offline_input "$@") || {
      printf '%s\n' 'Use account create/reset-password with --login NAME and --password-stdin, account disable-totp with --login NAME, or vault grant-admin with --vault globnotes and --login NAME.' >&2
      return 65
    }
    if [[ "$input" == password ]]; then
      if [[ -t 0 ]]; then
        printf '%s\n' 'Redirect a private password file or pipe the password to stdin; do not type it into the terminal.' >&2
        return 65
      fi
    else
      exec < /dev/null
    fi
    app_maintenance_acquire globnotes || return $?
    if ! gn_v3_stock_unit || [[ ! -x /opt/globnotes/runtime/deno || ! -f /opt/globnotes/server/auth/cli.ts || ! -f /opt/globnotes/runtime/dependency-lock/deno.lock ]]; then
      printf '%s\n' 'Recovery requires the installer-managed Globnotes v3 service and runtime. Check the unit, drop-ins and systemctl daemon-reload.' >&2
      return 65
    fi
    gn_stopped || {
      local status=$?
      printf '%s\n' 'Stop globnotes.service and wait for its processes to exit before recovery.' >&2
      return "$status"
    }
    properties=$(gn_service_context) || return $?
    mapfile -t context <<< "$properties"
    command_line=(/opt/globnotes/runtime/deno run --cached-only
      --lock=/opt/globnotes/runtime/dependency-lock/deno.lock --allow-read --allow-write --allow-env --allow-net
      server/auth/cli.ts "$@")
    # systemd opens the env files and passes the already open stdin descriptor.
    # Do not allocate a PTY, interpolate argv, or capture the password in Bash.
    systemd-run --quiet --wait --pipe --collect --expand-environment=no \
      --property=Type=exec --property=NoNewPrivileges=true "${context[@]/#/--property=}" -- "${command_line[@]}"
  }
  gn_publish_offline() (
    [[ "$1" == 3 ]] || return 0
    local helper=/usr/local/sbin/globnotes-offline temporary
    [[ -f /opt/globnotes/server/auth/cli.ts ]] || return 65
    install -d -- "${helper%/*}" || return $?
    temporary=$(mktemp "${helper}.XXXXXX") || return $?
    trap 'rm -f -- "$temporary"' EXIT
    {
      printf '#!/bin/bash -p\nset +x +v\nset -euo pipefail\n' &&
        app_maintenance_contents &&
        declare -f gn_service_context gn_unit gn_v3_stock_unit gn_stopped gn_offline_input gn_offline_main &&
        printf 'gn_offline_main "$@"\n'
    } > "$temporary" || return $?
    chmod 700 -- "$temporary" && mv -fT -- "$temporary" "$helper"
  )
  gn_running_pid() {
    local pid group process_group
    pid=$(systemctl show globnotes.service --property=MainPID --value) || return $?
    group=$(systemctl show globnotes.service --property=ControlGroup --value) || return $?
    [[ "$pid" =~ ^[1-9][0-9]*$ && -r "/proc/$pid/environ" && "$group" == /* ]] || return 75
    [[ "/proc/$pid/exe" -ef /opt/globnotes/runtime/deno ]] || return 75
    process_group=$(< "/proc/$pid/cgroup") || return 75
    [[ "$process_group" == "0::$group" ]] || return 75
    printf '%s\n' "$pid"
  }
  gn_v3_check_active_roots() {
    local expected=$1 pid actual
    pid=$(gn_running_pid) && actual=$(gn_v3_read_root_digest "/proc/$pid/environ") &&
      [[ "$actual" == "$expected" && "$(gn_running_pid)" == "$pid" ]] || return 65
  }
  gn_v3_check_process_cache() (
    set +x +v
    local record='' cache_path='' seen=0 actual
    while IFS= read -r -d '' record; do
      [[ "$record" == DENO_DIR=* ]] || continue
      [[ "$seen" == 0 ]] || return 65
      cache_path=${record#*=}
      seen=1
    done < "$1"
    [[ "$seen" == 1 && -z "$record" ]] || return 65
    actual=$(gn_path "$cache_path") || return 65
    [[ "$actual" == "$2" ]] || return 65
  )
  gn_v3_check_active_cache() {
    local expected=$1 pid
    pid=$(gn_running_pid) && gn_v3_check_process_cache "/proc/$pid/environ" "$expected" &&
      [[ "$(gn_running_pid)" == "$pid" ]] || return 65
  }
  gn_v3_check_active_config() {
    local expected_digest=$1 expected_cache=$2 layout
    layout=$(gn_v3_layout /opt/globnotes/VERSION) || return $?
    if [[ "$layout" == multi ]]; then
      gn_v3_check_active_cache "$expected_cache"
    else
      # An explicit 3.1-to-3.0 pin needs the now-installed legacy projection;
      # a 3.1 process does not provide the legacy startup root record.
      if [[ -z "$expected_digest" ]]; then
        local notes state instance_state cache host port prefix health_host
        gn_v3_config "$layout" && [[ "$cache" == "$expected_cache" ]] || return 65
        expected_digest=$(gn_v3_root_digest "$notes" "$state" "$instance_state" "$cache") || return $?
      fi
      gn_v3_check_active_roots "$expected_digest"
    fi
  }
  gn_env_line() {
    local value=$2
    value=${value//\\/\\\\}
    value=${value//\"/\\\"}
    value=${value//\$/\\\$}
    value=${value//\`/\\\`}
    printf '%s="%s"\n' "$1" "$value"
  }
  gn_directory() {
    local path=$1
    if [[ ! -e "$path" ]]; then
      # Create only missing components. Existing mounts and their metadata belong
      # to the operator, even when they are not writable by this account.
      local parent
      parent=$(dirname -- "$path") || return $?
      [[ -d "$parent" ]] || gn_directory "$parent" || return $?
      mkdir -m 750 -- "$path" || return $?
      chown globnotes:globnotes -- "$path" || return $?
    fi
    runuser -u globnotes -- test -r "$path" && runuser -u globnotes -- test -w "$path" && runuser -u globnotes -- test -x "$path" || {
      msg_error "Give the globnotes account read/write/traverse access to $path inside the LXC; existing mount ownership was preserved."
      return 77
    }
  }
  gn_revision() {
    local tag=$1 encoded response raw_ref object kind sha i seen='|'
    encoded=$(jq -nr --arg tag "$tag" '$tag|@uri') || return $?
    local -a headers=(-H 'Accept: application/vnd.github+json')
    [[ -z "${GITHUB_TOKEN:-}" ]] || headers+=(-H "Authorization: Bearer $GITHUB_TOKEN")
    response=$(curl -fsSL --connect-timeout 15 --max-time 60 "${headers[@]}" "https://api.github.com/repos/alexindigo/globnotes/git/ref/tags/$encoded") || return $?
    raw_ref=$(jq -er .ref <<< "$response") || return 250
    [[ "$raw_ref" == "refs/tags/$tag" ]] || return 250
    for ((i = 0; i < 12; i++)); do
      object=$(jq -ce '.object | select(type=="object")' <<< "$response") || return 250
      kind=$(jq -er .type <<< "$object") || return 250
      sha=$(jq -er .sha <<< "$object") || return 250
      [[ "$sha" =~ ^[0-9a-f]{40}$ && "$seen" != *"|$sha|"* ]] || return 250
      [[ "$kind" != commit ]] || {
        printf '%s\n' "$sha" || return $?
        return 0
      }
      [[ "$kind" == tag ]] || return 250
      seen+="$sha|"
      response=$(curl -fsSL --connect-timeout 15 --max-time 60 "${headers[@]}" "https://api.github.com/repos/alexindigo/globnotes/git/tags/$sha") || return $?
    done
    return 250
  }
  gn_release_tags() {
    # Use one Release predicate for list, exact selection and deploy results.
    # Sort numeric components by length and digits (no integer conversion).
    jq -r --arg pattern "$gn_version_pattern" '
      def published:
        type=="object" and (.id|type)=="number" and .id>0 and (.id|floor)==.id and
        (.published_at|type)=="string" and (.published_at|length)>0 and
        .url==("https://api.github.com/repos/alexindigo/globnotes/releases/"+(.id|tostring)) and
        .draft==false and .prerelease==false and
        (.tag_name|type=="string" and test($pattern+"\\z"));
      (if type=="object" then [.] else . end) | map(select(published) | .tag_name) |
      sort_by(ltrimstr("v") | split(".") | map([length,.])) | reverse[]' "$1" || return 250
  }
  gn_release() {
    local file=$1 tag=$2 major=$3 tags
    gn_require_major "$tag" "$major" || return 250
    tags=$(gn_release_tags "$file") || return $?
    [[ "$tags" == "$tag" ]] || return 250
  }
  gn_select_release() {
    local request=$1 major=$2 dir=$3 tag tags http_status
    local -n selected_out=$4 held_back_out=$5
    selected_out='' held_back_out=''
    if [[ "$request" != latest ]]; then
      gn_require_major "$request" "$major" || return $?
      _gh_release_json alexindigo/globnotes "$request" '' "$dir/selected.json" || return $?
      tag=$(jq -er .tag_name "$dir/selected.json") || return 250
      gn_release "$dir/selected.json" "$tag" "$major" || return $?
      [[ "${tag#v}" == "${request#v}" ]] || return 250
      selected_out=$tag
      return 0
    fi
    _github_release_list alexindigo/globnotes "$dir/release-list.json" http_status || return $?
    tags=$(gn_release_tags "$dir/release-list.json") || return $?
    while IFS= read -r tag; do
      if [[ -z "$selected_out" ]] && gn_require_major "$tag" "$major"; then selected_out=$tag; fi
      if [[ "$major" == 2 && -z "$held_back_out" ]] && gn_require_major "$tag" 3; then held_back_out=$tag; fi
    done <<< "$tags"
    [[ -n "$selected_out" ]] || {
      msg_error "No published stable Globnotes release found on v$major"
      return 250
    }
  }
  gn_admit_archive() {
    local version_file=$1 tag=$2 major=$3 version
    [[ -f "$version_file" ]] || return 250
    version=$(< "$version_file") || return 250
    gn_require_major "$version" "$major" || return 250
    [[ "$version" == "${tag#v}" ]] || return 250
  }
  gn_download() {
    local tag=$1 major=$2 revision again pin line build_pin='' runtime_pin='' arch actual
    gn_require_major "$tag" "$major" || return $?
    revision=$(gn_revision "$tag") || return $?
    # Both helper marker outputs belong to this operation's private HOME.
    HOME="$stage/helper-home" var_appversion='' fetch_and_deploy_gh_release globnotes alexindigo/globnotes tarball "$tag" "$stage/source" '' '' "$stage/deployed.json" || return $?
    gn_release "$stage/deployed.json" "$tag" "$major" || return $?
    again=$(gn_revision "$tag") || return $?
    [[ "$revision" == "$again" ]] || return 250
    gn_admit_archive "$stage/source/VERSION" "$tag" "$major" || return $?
    [[ ! -e "$stage/source/runtime" && ! -L "$stage/source/runtime" ]] || return 65
    while IFS= read -r line || [[ -n "$line" ]]; do
      if [[ "$line" == FROM*denoland/deno:* ]]; then
        if [[ "$line" =~ ^FROM[[:space:]]+--platform=\$BUILDPLATFORM[[:space:]]+denoland/deno:([0-9]+\.[0-9]+\.[0-9]+)[[:space:]]+AS[[:space:]]+build$ && -z "$build_pin" ]]; then
          build_pin=${BASH_REMATCH[1]}
        elif [[ "$line" =~ ^FROM[[:space:]]+denoland/deno:alpine-([0-9]+\.[0-9]+\.[0-9]+)$ && -z "$runtime_pin" ]]; then
          runtime_pin=${BASH_REMATCH[1]}
        else return 65; fi
      fi
    done < "$stage/source/Dockerfile"
    [[ -n "$build_pin" && "$build_pin" == "$runtime_pin" ]] || return 65
    pin=$build_pin
    arch=$(get_system_arch dpkg x86_64 aarch64) || return $?
    [[ "$arch" == x86_64 || "$arch" == aarch64 ]] || return 65
    HOME="$stage/helper-home" var_appversion='' fetch_and_deploy_gh_release deno denoland/deno prebuild "v$pin" "$stage/source/runtime" "deno-$arch-unknown-linux-gnu.zip" || return $?
    chmod 755 "$stage/source/runtime/deno" || return $?
    actual=$("$stage/source/runtime/deno" --version) || return $?
    [[ "${actual%%$'\n'*}" == "deno $pin (stable)" || "${actual%%$'\n'*}" == "deno $pin (stable, release, $arch-unknown-linux-gnu)" ]] || return 250
    gn_env_line GLOBNOTES_REVISION "$revision" > "$stage/source/runtime/release.env" || return $?
    release_version=${tag#v}
    release_revision=$revision
  }
  gn_build() {
    local released_lock_hash after_lock_hash
    released_lock_hash=$(sha256sum "$stage/source/deno.lock") || return $?
    released_lock_hash=${released_lock_hash%% *}
    chown -R globnotes:globnotes -- "$stage/source" || return $?
    chmod 755 "$stage" || return $?
    install -d -o globnotes -g globnotes -m 750 "$stage/build-home" "$stage/build-tmp" || return $?
    (
      cd "$stage/source" || return $?
      $STD runuser -u globnotes -- env -i PATH="$stage/source/runtime:/usr/bin:/bin" HOME="$stage/build-home" TMPDIR="$stage/build-tmp" DENO_DIR="$candidate_cache" deno install --frozen || return $?
      $STD runuser -u globnotes -- env -i PATH="$stage/source/runtime:/usr/bin:/bin" HOME="$stage/build-home" TMPDIR="$stage/build-tmp" DENO_DIR="$candidate_cache" deno task build:client || return $?
      $STD runuser -u globnotes -- env -i PATH="$stage/source/runtime:/usr/bin:/bin" HOME="$stage/build-home" TMPDIR="$stage/build-tmp" DENO_DIR="$candidate_cache" deno cache "$@" || return $?
    ) || return $?
    after_lock_hash=$(sha256sum "$stage/source/deno.lock") || return $?
    [[ "${after_lock_hash%% *}" == "$released_lock_hash" ]] || return 250
    [[ -s "$stage/source/client/dist/index.html" ]] || return 250
    chown -R root:root -- "$stage/source" || return $?
    # Deno's auto node_modules and startup HTML stamping are writable; source,
    # runtime and notices remain root-owned. Cache is independently writable.
    chown -R globnotes:globnotes -- "$stage/source/node_modules" || return $?
    chown globnotes:globnotes -- "$stage/source/client/dist/index.html" || return $?
    chmod -R a+rX -- "$stage/source" || return $?
    # Deno atomically records approved dynamic imports in generation-owned
    # metadata. The published lock and application root stay read-only.
    install -d -o globnotes -g globnotes -m 750 "$stage/source/runtime/dependency-lock" || return $?
    install -o globnotes -g globnotes -m 600 "$stage/source/deno.lock" "$stage/source/runtime/dependency-lock/deno.lock" || return $?
    printf '%s  deno.lock\n' "$released_lock_hash" > "$stage/source/runtime/released-lock.sha256" || return $?
    chmod 644 "$stage/source/runtime/released-lock.sha256" || return $?
    if [[ "$major" == 3 ]]; then gn_write_v3_launcher "$stage/source/runtime/launch" || return $?; fi
  }
  gn_health_authority() {
    local LC_ALL=C host=$1 port=$2 prefix=$3 health_host=$4
    local dns='[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?\.?'
    local ip6='[0-9A-Fa-f.]*:[0-9A-Fa-f:.]*'
    [[ "$host" =~ ^($dns|$ip6)$ ]] || return 65
    [[ "$port" =~ ^[0-9]{1,5}$ ]] && ((10#$port > 0 && 10#$port <= 65535)) || return 65
    [[ -z "$prefix" || ("$prefix" == /* && "$prefix" != */ && "$prefix" != *[[:space:][:cntrl:]?#\\]*) ]] || return 65
    [[ -z "$health_host" || "$health_host" =~ ^($dns|\[$ip6\])(:[0-9]{1,5})?$ ]] || return 65
  }
  gn_health() {
    local host=$1 port=$2 prefix=$3 health_path=$4 health_host=${5:-} base body i
    local -a options=(--globoff --noproxy '*' -fsS --connect-timeout 2 --max-time 5)
    gn_health_authority "$host" "$port" "$prefix" "$health_host" || return $?
    if [[ -n "$health_host" ]]; then options+=(--header "Host: $health_host"); fi
    case "$host" in 0.0.0.0) host=127.0.0.1 ;; ::) host='[::1]' ;; *:*) host="[$host]" ;; esac
    base="http://$host:$port$prefix"
    for ((i = 0; i < 30; i++)); do
      if [[ -z "$health_path" ]] || { body=$(curl "${options[@]}" "$base$health_path") && jq -e '. == "OK"' <<< "$body" > /dev/null; }; then
        if body=$(curl "${options[@]}" "$base/_/api/config"); then
          if jq -e --arg version "$release_version" --arg revision "$release_revision" '.version==$version and .revision==$revision' <<< "$body" > /dev/null; then return 0; fi
        fi
      fi
      sleep 1 || return $?
    done
    return 22
  }
  gn_update_due() {
    local request=$1 installed=$2 candidate=${3#v} sorted
    if [[ "$request" == latest && "$candidate" != "$installed" ]]; then
      sorted=$(printf '%s\n' "$installed" "$candidate" | LC_ALL=C sort -V) || return $?
      if [[ "${sorted%%$'\n'*}" != "$installed" ]]; then
        msg_error "Newest release on the installed line ($candidate) is older than Globnotes $installed; refusing an automatic downgrade."
        return 65
      fi
    fi
    [[ "$candidate" != "$installed" || "${UPDATE_FORCE:-}" == 1 ]]
  }
  gn_report_hold_back() {
    if [[ -n "$1" ]]; then
      msg_warn "Globnotes $1 requires migration and is held back; this installation stays on v2."
    fi
  }
GN_RECIPE
)

# Source-only: frozen bundles carry the hook and recipe, not these functions.
gn_require_drained_updater() {
  local updater=$1 fd
  [[ -d /proc/self/fd ]] || {
    printf 'Cannot inspect running update commands without procfs.\n' >&2
    return 69
  }
  [[ -e "$updater" ]] || return 0
  # Match the inode, including when Bash opened the command via /usr/bin/update.
  # Legacy bundles may not take our lock. Suspend new legacy starts until cutover.
  for fd in /proc/[0-9]*/fd/[0-9]*; do
    if [[ "$fd" -ef "$updater" ]]; then
      printf 'Globnotes update is still running; let it finish before refreshing the updater.\n' >&2
      return 75
    fi
  done
}

gn_refresh_updater() (
  local NSAPP=globnotes core bundle
  if [[ $# != 1 ]]; then
    printf 'Use --refresh-updater without other options.\n' >&2
    return 65
  fi
  if [[ $EUID != 0 ]] || command -v pveversion > /dev/null; then
    printf 'Run --refresh-updater as root inside the installed Globnotes container.\n' >&2
    return 69
  fi
  # shellcheck source=/dev/null
  source /dev/stdin <<< "$var_lxc_globnotes_recipe" || return "$?"
  [[ -x /opt/globnotes/runtime/deno && -f /etc/globnotes/env && -f /etc/systemd/system/globnotes.service ]] &&
    gn_installed_version /opt/globnotes/VERSION "$HOME/.globnotes" /opt/globnotes/runtime/release.env > /dev/null || {
    printf 'Updater refresh requires an installed native Globnotes with a matching healthy version marker.\n' >&2
    return 65
  }
  # Load only the framework owners required to publish, not the LXC bootstrap.
  core=$(curl -fsSL --connect-timeout 10 "$REPO_BASE/misc/core.func") || return "$?"
  bundle=$(curl -fsSL --connect-timeout 10 "$REPO_BASE/misc/bundle.func") || return "$?"
  # shellcheck source=/dev/null
  source /dev/stdin <<< "$core" || return "$?"
  # shellcheck source=/dev/null
  source /dev/stdin <<< "$bundle" || return "$?"
  if ! declare -F app_maintenance_begin publish_lxc_update_bundle > /dev/null; then
    printf 'Updater refresh requires matching current LXC framework source.\n' >&2
    return 65
  fi
  printf 'Pause manual and scheduled updates until updater refresh succeeds.\n' >&2
  app_maintenance_begin "$NSAPP" || return "$?"
  gn_require_drained_updater /usr/local/sbin/update || return "$?"
  publish_lxc_update_bundle update_script --script-id globnotes -- \
    --requirements "$var_cpu" "$var_ram" -- || return "$?"
  printf 'Refreshed the Globnotes update command without changing the deployment.\n'
)

function install_script() {
  # shellcheck source=/dev/null
  source /dev/stdin <<< "$var_lxc_globnotes_recipe" || return $?
  local notes state cache=/var/cache/globnotes stage candidate_cache marker_stage='' release_version release_revision status=0
  local request=${var_appversion:-$var_lxc_globnotes_initial_release} major=3 selected_tag held_back_tag
  local gn_notes_key gn_state_key gn_host_key gn_port_key gn_health_path
  local -a gn_cache_entries
  if [[ "$request" != latest ]]; then major=$(gn_version_major "$request") || return $?; fi
  gn_config_contract "$major" || return $?
  notes=$(gn_path /var/lib/globnotes/notes) || return $?
  state=$(gn_install_state "$major" "$notes" "${var_lxc_globnotes_index_path:-}" "${var_lxc_globnotes_metadata_path:-}") || return $?
  if ! gn_roots "$major" "$notes" "$state" "$cache" ||
    { [[ "$major" == 3 ]] && ! gn_v3_install_roots "$notes" "$state" "$cache"; }; then
    msg_error 'State, notes, cache and installer paths must not overlap'
    return 65
  fi
  [[ ! -e /opt/globnotes && ! -L /opt/globnotes && ! -e /etc/globnotes/env ]] || return 65
  $STD apt install -y --no-install-recommends ca-certificates curl jq unzip || return $?
  if ! id globnotes > /dev/null 2>&1; then
    useradd --system --user-group --home-dir /var/lib/globnotes --no-create-home --shell /usr/sbin/nologin globnotes || return $?
  fi
  gn_directory "$notes" || return $?
  gn_directory "$state" || return $?
  gn_directory "$cache" || return $?
  gn_directory /var/lib/globnotes/tmp || return $?
  install -d -m 755 /opt/globnotes-builds || return $?
  stage=$(mktemp -d /opt/globnotes-builds/install.XXXXXX) || return $?
  mkdir -m 700 "$stage/helper-home" || return $?
  candidate_cache=$cache
  gn_select_release "$request" "$major" "$stage" selected_tag held_back_tag || status=$?
  if [[ "$status" == 0 ]]; then gn_download "$selected_tag" "$major" || status=$?; fi
  if [[ "$status" == 0 ]]; then gn_build "${gn_cache_entries[@]}" || status=$?; fi
  if [[ "$status" == 0 ]]; then
    install -d -m 750 -o root -g globnotes /etc/globnotes || return $?
    gn_install_env "$major" "$var_lxc_globnotes_index_path" > /etc/globnotes/env || return $?
    chmod 640 /etc/globnotes/env || return $?
    chown root:globnotes /etc/globnotes/env || return $?
    mv -T -- "$stage/source" /opt/globnotes || return $?
    gn_unit "$major" > /etc/systemd/system/globnotes.service || return $?
    systemctl daemon-reload || return $?
    systemctl enable --now globnotes || status=$?
    if [[ "$status" == 0 ]]; then gn_health 0.0.0.0 80 '' "$gn_health_path" || status=$?; fi
    if [[ "$status" == 0 ]]; then
      # The real marker may be on a different filesystem from /opt. Allocate
      # beside it so publication is a rename, never mv's cross-device copy.
      marker_stage=$(mktemp "$HOME/.globnotes.XXXXXX") || status=$?
      if [[ "$status" == 0 ]]; then printf '%s\n' "$release_version" > "$marker_stage" || status=$?; fi
      if [[ "$status" == 0 ]]; then mv -T -- "$marker_stage" "$HOME/.globnotes" || status=$?; fi
    fi
    if [[ "$status" != 0 ]]; then systemctl stop globnotes || msg_error 'Failed fresh service retained; inspect globnotes.service'; fi
  fi
  local cleanup_status=0
  if [[ -n "$marker_stage" && -e "$marker_stage" ]]; then rm -f -- "$marker_stage" || cleanup_status=$?; fi
  _deploy_remove_owned_trees "$stage" || cleanup_status=$?
  [[ "$status" != 0 ]] || status=$cleanup_status
  if [[ "$status" == 0 ]]; then gn_publish_offline "$major" || status=$?; fi
  return "$status"
}

function post_install_script() {
  msg_ok "Completed successfully!\n"
  echo -e "${INFO}${YW}Open http://${IP}/ and complete the first-run setup wizard.${CL}"
  echo -e "${INFO}${YW}Notes: /var/lib/globnotes/notes; operator environment: /etc/globnotes/env.${CL}"
  echo -e "${INFO}${YW}Back up notes and the complete application-state directory, including authentication and plugins.${CL}"
}

function update_script() {
  # shellcheck source=/dev/null
  source /dev/stdin <<< "$var_lxc_globnotes_recipe" || return $?
  gn_read_roots() {
    # Only selected public deployment settings leave the probe. Never source
    # operator text, nor print its complete environment (which may hold secrets).
    local file=$1 entry key value allowed
    local -a entries
    gn_notes=/var/lib/globnotes/notes
    gn_state=''
    gn_cache=/var/cache/globnotes
    gn_host=0.0.0.0
    # This is the application's absent-variable default. Fresh installation
    # separately persists its explicit standard-port choice of 80.
    gn_port=8080
    gn_prefix=''
    gn_health_host=''
    [[ -r "$file" ]] || return 77
    while IFS= read -r -d '' entry; do
      key=${entry%%=*}
      value=${entry#*=}
      case "$key" in
        "$gn_notes_key") gn_notes=$value ;;
        "$gn_state_key") gn_state=$value ;;
        DENO_DIR) gn_cache=$value ;;
        "$gn_host_key") gn_host=$value ;;
        "$gn_port_key") gn_port=$value ;;
        GLOBNOTES_PATH_PREFIX) gn_prefix=$value ;;
        GLOBNOTES_ALLOWED_HOSTS)
          IFS=, read -r -a entries <<< "${value//[[:space:]]/}"
          for allowed in "${entries[@]}"; do
            if [[ -n "$allowed" ]]; then
              gn_health_host=$allowed
              break
            fi
          done
          ;;
      esac
    done < "$file" || return $?
    gn_notes=$(gn_path "$gn_notes") || return $?
    gn_state=$(gn_path "${gn_state:-$gn_notes/.globnotes}") || return $?
    gn_cache=$(gn_path "$gn_cache") || return $?
    gn_roots 2 "$gn_notes" "$gn_state" "$gn_cache" || return 65
    gn_health_authority "$gn_host" "$gn_port" "$gn_prefix" "$gn_health_host"
  }
  gn_remove() {
    # Fresh mount containment guard from the existing deployment helper. No
    # sweep of old siblings: only paths allocated by this invocation are passed.
    _deploy_remove_owned_trees "$1"
  }
  gn_movable() {
    local mount
    [[ -r /proc/self/mountinfo ]] || return 252
    while read -r _ _ _ _ mount _; do
      mount=${mount//\\040/ }
      mount=${mount//\\011/$'\t'}
      mount=${mount//\\012/$'\n'}
      mount=${mount//\\134/$'\\'}
      [[ "$mount" != "$1" && "$mount" != "$1/"* ]] || return 65
    done < /proc/self/mountinfo
  }

  render_header || return $?
  check_container_storage || return $?
  check_container_resources || return $?
  [[ -x /opt/globnotes/runtime/deno && -f /etc/globnotes/env ]] || {
    msg_error 'This updater requires a native-Deno installation created by this script'
    return 65
  }
  local stage candidate_cache='' retired_cache='' retired_code='' marker_stage='' release_version release_revision
  local gn_notes gn_state gn_cache gn_host gn_port gn_prefix gn_health_host notes state instance_state cache host port prefix health_host
  local gn_notes_key gn_state_key gn_host_key gn_port_key gn_health_path
  local -a gn_cache_entries
  local active pid root_digest='' cache_parent due=0 status=0 cleanup_status=0 was_running=0
  local installed_version major request=${var_appversion:-latest} selected_tag held_back_tag
  local code_retired=0 code_published=0 cache_retired=0 cache_published=0 marker_published=0
  installed_version=$(gn_installed_version /opt/globnotes/VERSION "$HOME/.globnotes" /opt/globnotes/runtime/release.env) || {
    msg_error 'Cannot establish installed Globnotes identity. Check that /opt/globnotes/VERSION, the healthy marker and runtime/release.env belong to the same healthy installation.'
    return 65
  }
  major=$(gn_version_major "$installed_version") || return $?
  if [[ "$request" != latest ]] && ! gn_require_major "$request" "$major"; then
    msg_error "Globnotes v$major updates require a stable v$major pin; changing major versions requires migration."
    return 65
  fi
  gn_config_contract "$major" || return $?
  stage=$(mktemp -d /opt/globnotes-builds/update.XXXXXX) || return $?
  mkdir -m 700 "$stage/helper-home" || return $?
  gn_preflight() {
    local cache_device parent_device code_device stage_device layout
    if [[ "$major" == 3 ]]; then
      gn_v3_stock_unit || {
        msg_error 'Cannot reproduce the Globnotes v3 service context. Restore the installer unit without drop-ins and run systemctl daemon-reload before retrying.'
        return 65
      }
      layout=$(gn_v3_layout /opt/globnotes/VERSION) || return $?
      gn_v3_config "$layout" && gn_health_authority "$host" "$port" "$prefix" "$health_host" || {
        msg_error 'Cannot establish the configured Globnotes v3 roots and listener. Check the service configuration and installed runtime.'
        return 65
      }
      if [[ "$layout" == legacy ]]; then root_digest=$(gn_v3_root_digest "$notes" "$state" "$instance_state" "$cache") || return $?; fi
    else
      # Keep the complete environment root-private even after stage traversal opens.
      (
        umask 077
        systemd-run --quiet --wait --pipe --collect --property=User=globnotes \
          --property=EnvironmentFile=/etc/globnotes/env \
          --property=EnvironmentFile=/opt/globnotes/runtime/release.env /usr/bin/env -0 > "$stage/configured.env0"
      ) || return $?
      gn_read_roots "$stage/configured.env0" || return $?
      notes=$gn_notes state=$gn_state cache=$gn_cache host=$gn_host port=$gn_port prefix=$gn_prefix health_host=$gn_health_host
    fi
    active=$(systemctl show globnotes.service --property=ActiveState --value) || return $?
    case "$active" in active) was_running=1 ;; inactive | failed) ;; *) return 75 ;; esac
    if [[ "$was_running" == 1 ]]; then
      if [[ "$major" == 3 ]]; then
        gn_v3_check_active_config "$root_digest" "$cache" || {
          msg_error 'Cannot confirm the configured paths match the running Globnotes v3 service. Review your configuration, then run systemctl restart globnotes and retry. No data was relocated.'
          return 65
        }
      else
        pid=$(gn_running_pid) || return $?
        gn_read_roots "/proc/$pid/environ" || return $?
        [[ "$notes" == "$gn_notes" && "$state" == "$gn_state" && "$cache" == "$gn_cache" ]] || {
          msg_error 'Configured persistent roots differ from the running service. Apply the operator configuration explicitly before updating; no data was relocated.'
          return 65
        }
      fi
    fi
    # The cache root itself must be a movable directory on its parent's filesystem.
    [[ -d "$cache" && ! -L "$cache" && ! -L /opt/globnotes ]] || return 65
    cache_parent=$(dirname -- "$cache") || return $?
    cache_device=$(stat -c %d -- "$cache") || return $?
    parent_device=$(stat -c %d -- "$cache_parent") || return $?
    code_device=$(stat -c %d /opt/globnotes) || return $?
    stage_device=$(stat -c %d "$stage") || return $?
    [[ "$cache_device" == "$parent_device" && "$code_device" == "$stage_device" ]] || return 65
    gn_movable "$cache" || return $?
    gn_movable /opt/globnotes || return $?
    gn_select_release "$request" "$major" "$stage" selected_tag held_back_tag || return $?
    if gn_update_due "$request" "$installed_version" "$selected_tag"; then
      due=1
    else
      local check_status=$?
      [[ "$check_status" == 1 ]] || return "$check_status"
    fi
  }
  gn_preflight || status=$?
  if [[ "$status" != 0 ]]; then
    gn_remove "$stage" || msg_error "Failed preflight ($status); retained $stage"
    return "$status"
  fi
  if [[ "$due" == 0 ]]; then
    release_revision=$(gn_revision "$selected_tag") || status=$?
    if [[ "$status" == 0 ]]; then
      [[ $(< /opt/globnotes/VERSION) == "${selected_tag#v}" ]] &&
        grep -Fxq "GLOBNOTES_REVISION=\"$release_revision\"" /opt/globnotes/runtime/release.env || status=250
    fi
    if [[ "$status" == 0 ]]; then gn_publish_offline "$major" || status=$?; fi
    if [[ "$status" == 0 ]]; then
      msg_ok "Globnotes $installed_version is current on v$major"
      gn_report_hold_back "$held_back_tag"
    fi
    gn_remove "$stage" || cleanup_status=$?
    [[ "$status" != 0 ]] || status=$cleanup_status
    return "$status"
  fi
  msg_info "Updating Globnotes $installed_version to ${selected_tag#v} on v$major"
  gn_report_hold_back "$held_back_tag"
  status=0
  gn_download "$selected_tag" "$major" || status=$?
  if [[ "$status" == 0 ]]; then
    cp -a -- "$HOME/.globnotes" "$stage/old-marker" || status=$?
  fi
  if [[ "$status" == 0 ]]; then
    candidate_cache=$(mktemp -d "$cache.candidate.XXXXXX") || status=$?
  fi
  if [[ "$status" == 0 ]]; then
    retired_cache=$(mktemp -d "$cache.retired.XXXXXX") || status=$?
  fi
  if [[ "$status" == 0 ]]; then
    retired_code="$stage/retired-code"
    systemctl stop globnotes || status=$?
    if [[ "$status" == 0 ]]; then gn_stopped || status=$?; fi
    # Copy only after all old cache writers have stopped. Reflink/copy gives
    # mutable SQLite/cache metadata independent inodes, never hardlinks.
    if [[ "$status" == 0 ]]; then cp -a --reflink=auto -- "$cache/." "$candidate_cache/" || status=$?; fi
    if [[ "$status" == 0 ]]; then chown globnotes:globnotes "$candidate_cache" || status=$?; fi
    if [[ "$status" == 0 ]]; then gn_build "${gn_cache_entries[@]}" || status=$?; fi
    if [[ "$status" == 0 ]]; then mv -T -- /opt/globnotes "$retired_code" && code_retired=1 || status=$?; fi
    if [[ "$status" == 0 ]]; then mv -T -- "$stage/source" /opt/globnotes && code_published=1 || status=$?; fi
    if [[ "$status" == 0 ]]; then mv -T -- "$cache" "$retired_cache" && cache_retired=1 || status=$?; fi
    if [[ "$status" == 0 ]]; then mv -T -- "$candidate_cache" "$cache" && cache_published=1 || status=$?; fi
    if [[ "$status" == 0 ]]; then systemctl start globnotes || status=$?; fi
    if [[ "$status" == 0 ]]; then gn_health "$host" "$port" "$prefix" "$gn_health_path" "$health_host" || status=$?; fi
    if [[ "$status" == 0 && "$major" == 3 ]]; then
      gn_v3_check_active_config "$root_digest" "$cache" || {
        status=$?
        msg_error 'Cannot confirm the healthy Globnotes v3 candidate started with the expected paths; restoring the previous deployment.'
      }
    fi
    if [[ "$status" == 0 ]]; then marker_stage=$(mktemp "$HOME/.globnotes.XXXXXX") || status=$?; fi
    if [[ "$status" == 0 ]]; then printf '%s\n' "$release_version" > "$marker_stage" || status=$?; fi
    if [[ "$status" == 0 ]]; then mv -T -- "$marker_stage" "$HOME/.globnotes" && marker_published=1 || status=$?; fi
    if [[ "$status" == 0 ]]; then
      gn_publish_offline "$major" || {
        status=$?
        msg_error 'Cannot publish globnotes-offline; restoring the previous deployment.'
      }
    fi
    if [[ "$status" != 0 ]]; then
      local restore_status=0
      systemctl stop globnotes || restore_status=$?
      if [[ "$restore_status" == 0 ]]; then gn_stopped || restore_status=$?; fi
      if [[ "$restore_status" == 0 && "$code_published" == 1 ]]; then mv -T -- /opt/globnotes "$stage/failed-code" || restore_status=$?; fi
      if [[ "$restore_status" == 0 && "$code_retired" == 1 ]]; then mv -T -- "$retired_code" /opt/globnotes || restore_status=$?; fi
      if [[ "$restore_status" == 0 && "$cache_published" == 1 ]]; then mv -T -- "$cache" "$candidate_cache" || restore_status=$?; fi
      if [[ "$restore_status" == 0 && "$cache_retired" == 1 ]]; then mv -T -- "$retired_cache" "$cache" || restore_status=$?; fi
      if [[ "$restore_status" == 0 && "$marker_published" == 1 ]]; then mv -T -- "$stage/old-marker" "$HOME/.globnotes" || restore_status=$?; fi
      if [[ "$restore_status" == 0 && "$was_running" == 1 ]]; then systemctl start globnotes || restore_status=$?; fi
      if [[ "$restore_status" != 0 ]]; then
        msg_error "Update failed ($status); recovery incomplete ($restore_status). Retained $stage, $candidate_cache, $retired_cache; marker stage: $marker_stage."
        return "$status"
      fi
    elif [[ "$was_running" == 0 ]]; then
      # Validate a previously stopped deployment briefly, then restore its state.
      systemctl stop globnotes || status=$?
      if [[ "$status" == 0 ]]; then gn_stopped || status=$?; fi
    fi
  fi
  # Cleanup is checked and limited to this operation. Retire old code/cache
  # after the publication sequence; a cleanup fault remains a pending update.
  if [[ -n "$marker_stage" && -e "$marker_stage" ]]; then rm -f -- "$marker_stage" || cleanup_status=$?; fi
  if [[ -n "$retired_code" && -e "$retired_code" ]]; then gn_remove "$retired_code" || cleanup_status=$?; fi
  if [[ -n "$retired_cache" && -e "$retired_cache" ]]; then gn_remove "$retired_cache" || cleanup_status=$?; fi
  if [[ -n "$candidate_cache" && -e "$candidate_cache" ]]; then gn_remove "$candidate_cache" || cleanup_status=$?; fi
  if [[ "$cleanup_status" == 0 ]]; then gn_remove "$stage" || cleanup_status=$?; fi
  if [[ "$cleanup_status" != 0 ]]; then msg_error "Owned update artifacts retained at $stage / $retired_cache / $candidate_cache / $marker_stage (cleanup=$cleanup_status)"; fi
  [[ "$status" != 0 ]] || status=$cleanup_status
  return "$status"
}

if [[ "${1:-}" == --refresh-updater ]]; then
  gn_refresh_updater "$@"
  exit "$?"
fi

# shellcheck disable=SC1090
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "globnotes" -- "$@"
