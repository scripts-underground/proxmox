#!/usr/bin/env bash
# Real Mailpit footer, LXC source bootstrap, maintenance runner and publication.
# The private filesystem and external CLI models stand in for an installed CT.
# shellcheck disable=SC2034,SC2154
set -euo pipefail

if [[ ${MAILPIT_SOURCE_MODELS:-0} == 1 ]]; then
  unset BASH_ENV
  RUNTIME_HOOKS_MODELS_ONLY=1 source /repo/tests/runtime-hooks/mailpit.sh
  c=/case
  runtime_hooks_model
  case "$SOURCE_FAULT" in
    home-* | generic-*) printf '%s\n' "${HOME-unset}|${USER-unset}|${LOGNAME-unset}" > /case/entry-identity ;;
  esac
  if [[ "$SOURCE_FAULT" == generic-host ]]; then
    pveversion() { :; }
  fi
  if [[ "$SOURCE_FAULT" == generic-export-failure ]]; then
    readonly HOME
  fi
  if [[ "$SOURCE_FAULT" == stale ]]; then
    svc_activation_probe_contents() { printf 'stale emitter called\n' >> /case/unexpected; }
  fi
  source_receiving_context() {
    local key=$1 fd=$_APP_MAINTENANCE_FD
    local wrappers="/var/lib/scripts-underground/maintenance-locks/.$key.services" caller_path
    caller_path=$(< /case/profile-path)
    printf '%s\n' "${HOME-unset}|${USER-unset}|${LOGNAME-unset}" >> /case/receiving-identity
    printf '%s|%s|%s|%s\n' "$PATH" "$_APP_MAINTENANCE_KEY" "$fd" \
      "$(stat -Lc '%d:%i' "/proc/self/fd/$fd")" >> /case/receiving-owner
    cmp /case/expected-pending "/var/lib/scripts-underground/update-pending/$key" || return $?
    [[ "$PATH" == "$wrappers:$caller_path" && "$(type -P systemctl)" == "$wrappers/systemctl" ]] || return 96
    # Only the test executable is reached by this harmless manager invocation.
    command systemctl "$fd" "$caller_path"
  }
  whiptail() {
    printf '%s\n' "$*" > /case/menu
    printf 2 >&2
  }
  ip() {
    printf '%s\n' "$*" >> /case/ip
    printf '    inet 10.20.30.40/24\n'
  }
  apt-get() { printf '%s\n' "$*" >> /case/packages; }
  apt() { apt-get "$@"; }
  getent() {
    if [[ "$*" == 'hosts api.github.com' ]]; then
      printf '192.0.2.1 api.github.com\n'
    else
      command getent "$@"
    fi
  }
  curl() {
    local url='' out='' format='' file status=0 kind
    local -a args=("$@")
    while (($#)); do
      case "$1" in
        -o)
          out=$2
          shift
          ;;
        -w)
          format=$2
          shift
          ;;
        --connect-timeout | --speed-limit | --speed-time | --max-time | -m | -H) shift ;;
        https:*) url=$1 ;;
      esac
      shift
    done
    case "$url" in
      https://source-fixture.invalid/*)
        file=${url#https://source-fixture.invalid/}
        kind=stream
        if [[ -n "$out" ]]; then kind=staged; fi
        printf '%s %s\n' "$kind" "$file" >> /case/framework-requests
        [[ "$SOURCE_FAULT" != offline ]] || return 91
        [[ "$SOURCE_FAULT/$file" != blocked-bootstrap/misc/build.func ]] || return 22
        if [[ "$SOURCE_FAULT/$file" == missing-loader/misc/bundle.func ]]; then
          sed 's/^load_lxc_update_helpers()/old_bundle_no_live_loader()/' "/repo/$file"
          return
        fi
        if [[ "$SOURCE_FAULT/$file" == generic-host/misc/build.func ]]; then
          cat "/repo/$file" /case/host-model.sh
          return
        fi
        if [[ "$file" == misc/install.func && -n "$out" ]]; then
          flock -n -E 75 /var/lib/scripts-underground/maintenance-locks/mailpit.lock true || status=$?
          printf '%s\n' "$status" >> /case/helper-lock-status
          if [[ "$SOURCE_FAULT" == home-* ]]; then source_receiving_context mailpit || return $?; fi
          case "$SOURCE_FAULT" in
            unavailable) return 22 ;;
            transport-partial)
              head -c 4096 "/repo/$file" > "$out"
              return 18
              ;;
            empty)
              : > "$out"
              return 0
              ;;
            syntax)
              {
                cat "/repo/$file"
                printf '\nif\n'
              } > "$out"
              return 0
              ;;
            stale)
              sed 's/^svc_activation_probe_contents()/omitted_probe_contents()/' "/repo/$file" > "$out"
              return 0
              ;;
            helper-previous | helper-comment)
              if [[ -s /case/helper-sha256 ]]; then
                cat /case/second-install.func > "$out" || return $?
              else
                cat "/repo/$file" > "$out" || return $?
              fi
              sha256sum < "$out" >> /case/helper-sha256
              return
              ;;
          esac
        fi
        if [[ -n "$out" ]]; then cat "/repo/$file" > "$out"; else cat "/repo/$file"; fi
        ;;
      https://api.github.com/repos/axllent/mailpit/releases/*)
        if [[ "$SOURCE_FAULT" == home-* ]]; then source_receiving_context mailpit || return $?; fi
        if [[ "$SOURCE_FAULT" == helper-* ]]; then
          printf 'release selection\n' >> /case/requests
          return 99
        fi
        # Observe cutover and the live context at the first real release request.
        if [[ ! -s /usr/local/lib/mailpit-activation.py || ! -x /usr/local/sbin/update ]] ||
          cmp -s /case/old-command /usr/local/sbin/update; then
          printf 'release before cutover and checker publication\n' >> /case/unexpected
          return 94
        fi
        printf '%s|%s|%s|%s|%s|%s|%s|%s|%s\n' "$APP" "$NSAPP" "$LXC_REQUIRED_CPU" "$LXC_REQUIRED_RAM" \
          "$TMPDIR" "$STD" "${OS_TYPE:-missing}" "${PKG_MANAGER:-missing}" "${INIT_SYSTEM:-missing}" >> /case/context
        addon_release_curl "${args[@]}"
        ;;
      https://fixture.invalid/*)
        printf 'download\n' >> /case/order
        addon_release_download "$out" "$url"
        ;;
      *)
        printf 'unexpected curl %s %s\n' "$url" "$format" >> /case/unexpected
        return 97
        ;;
    esac
  }
  return
fi

ROOT=$(realpath "$(dirname "${BASH_SOURCE[0]}")/..")
RUNTIME_HOOKS_MODELS_ONLY=1 source "$ROOT/tests/runtime-hooks/mailpit.sh"

mailpit_lifetime_callback() {
  local mode=$1 caller=$2 status=0
  mailpit_probe_verdict=stale
  # shellcheck source=/dev/null
  source /usr/local/lib/mailpit-activation.sh
  trap 'printf "%s\n" "$mailpit_probe_verdict" > /case/lifetime-verdict' EXIT
  mktemp() {
    case "$mode" in
      scratch1) return 1 ;;
      scratch74) return 74 ;;
      *) command mktemp "$@" ;;
    esac
  }
  timeout() {
    local status=0
    [[ "$3" == /usr/bin/python3 && "$4" == -I && "$5" == /usr/local/lib/mailpit-activation.py ]] || return 99
    command timeout "$1" "$2" "$3" -I /case/lifetime-worker.py "$mode" || status=$?
    printf 'child-exited %s\n' "$status" >> /case/lifetime-events
    return "$status"
  }
  rm() {
    local root
    IFS= read -r root < /case/lifetime-receipt
    [[ "$#" == 3 && "$1" == -rf && "$2" == -- && "$3" == "$root" ]] || return 98
    printf 'cleanup-attempt\n' >> /case/lifetime-events
    case "$mode" in
      cleanup1) return 1 ;;
      cleanup72) return 72 ;;
    esac
    command rm "$@" || return "$?"
    printf 'root-removed\n' >> /case/lifetime-events
  }
  if [[ "$caller" == conditional ]]; then
    if mailpit_activation_probe 100 fixture 2; then status=0; else status=$?; fi
    return "$status"
  fi
  mailpit_activation_probe 100 fixture 2
}

mailpit_lifetime_cases() {
  local spec mode caller expected child status before want got tid
  local -a receipt
  mkdir -p "$c/lifetime-trust" "$c/receiving scratch/activation-ca.foreign"
  printf 'foreign view\n' > "$c/receiving scratch/activation-ca.foreign/keep"
  cp /usr/share/ca-certificates/mozilla/ISRG_Root_X1.crt "$c/lifetime-trust/roots.pem"
  tid=$(openssl x509 -in "$c/lifetime-trust/roots.pem" -noout -subject_hash)
  ln -s roots.pem "$c/lifetime-trust/$tid.0"
  mailpit_lifetime_worker > "$c/lifetime-worker.py"
  for spec in term:conditional:1:124 kill:plain:137:137 success:plain:0:0 error:conditional:65:65 \
    scratch1:plain:69:none scratch74:conditional:74:none cleanup1:plain:69:0 cleanup72:conditional:72:65; do
    IFS=: read -r mode caller expected child <<< "$spec"
    before=$failures
    : > "$c/lifetime-events"
    rm -f -- "$c/lifetime-receipt" "$c/lifetime-verdict"
    status=0
    chroot "$c" /usr/bin/env -i PATH=/usr/bin:/bin HOME=/home TMPDIR='/case/receiving scratch' \
      bash /repo/tests/mailpit-source-update.test.sh --lifetime "$mode" "$caller" > "$c/lifetime.log" 2>&1 || status=$?
    check "$status" "$expected" "$mode/$caller callback status"
    want=''
    [[ "$mode" != success ]] || want='fixture verdict'
    check "$(cat "$c/lifetime-verdict")" "$want" "$mode/$caller callback verdict"
    check "$(cat "$c/receiving scratch/activation-ca.foreign/keep")" 'foreign view' "$mode leaves unrelated view alone"
    if [[ "$child" == none ]]; then
      check "$(cat "$c/lifetime-events")" '' "$mode starts no child and performs no cleanup"
    else
      if [[ ! -f "$c/lifetime-receipt" ]]; then
        check missing present "$mode child emitted the actual trust-view receipt"
        cat "$c/lifetime.log" >&2
        continue
      fi
      mapfile -t receipt < "$c/lifetime-receipt"
      check "${receipt[4]}" 0o700 "$mode timed child receives private scratch"
      want='view-created'
      if [[ "$mode" == term || "$mode" == kill ]]; then want+=$'\nTERM'; fi
      want+=$'\n'"child-exited $child"$'\ncleanup-attempt'
      if [[ "$mode" == cleanup* ]]; then
        check "$(grep -c "child status $child; cleanup status ${mode#cleanup}" "$c/lifetime.log" || true)" 1 "$mode logs both statuses"
        check "$(test -d "$c${receipt[0]#/case}" && printf present || true)" present "$mode leaves its failed cleanup observable"
      else
        want+=$'\nroot-removed'
        got=''
        if [[ -e "$c${receipt[0]#/case}" || -e "$c${receipt[1]#/case}" || -L "$c${receipt[2]#/case}" ]]; then
          got=present
        fi
        check "$got" '' "$mode exact root, view and hash link are absent"
      fi
      check "$(cat "$c/lifetime-events")" "$want" "$mode child/cleanup event order"
      check "$(test -e "/proc/${receipt[3]}" && printf alive || true)" '' "$mode no child remains"
      printf 'LIFETIME %s/%s root=%s view=%s link=%s pid=%s mode=%s\n' "$mode" "$caller" "${receipt[@]}"
    fi
    printf 'LIFETIME %s/%s child=%s callback=%s events=%s failures=%s\n' \
      "$mode" "$caller" "$child" "$status" "$(paste -sd , "$c/lifetime-events")" "$((failures - before))"
    if ((failures > before)); then cat "$c/lifetime.log" >&2; fi
  done
}

mailpit_source_child() {
  local name status=0 invocation entry=/repo/scripts/lxc/mailpit.sh
  for name in lib lib64 share sbin; do
    mount --bind "/usr/$name" "$c/usr/$name"
    mount -o remount,bind,ro "$c/usr/$name"
  done
  mount -t overlay overlay -o "lowerdir=/usr/bin,upperdir=$c/bin-upper,workdir=$c/bin-work" "$c/usr/bin"
  # The outer VM is a PVE host, but the isolated filesystem represents a CT.
  rm -f -- "$c/usr/bin/pveversion"
  for name in /proc /dev /etc/alternatives; do
    mount --bind "$name" "$c$name"
    mount -o remount,bind,ro "$c$name"
  done
  mount --bind "$ROOT" "$c/repo"
  mount -o remount,bind,ro "$c/repo"
  mount --bind "$c" "$c/case"
  mount --bind "$c/local" "$c/usr/local"
  mount --bind "$c/state" "$c/var/lib/scripts-underground/update-pending"
  ln -s /usr/local/sbin/update "$c/usr/bin/update"
  stat -c '%i:%a:%F' "$c/usr/bin/update" > "$c/alias-before"

  local -a source_env=(PATH=/usr/bin:/bin TERM=dumb
    TMPDIR='/case/receiving scratch' BASH_ENV=/case/models.sh MAILPIT_SOURCE_MODELS=1 STRICT_UNSET=1
    REPO_BASE=https://source-fixture.invalid var_cpu=1 var_ram=512 var_lxc_tmpdir='/case/receiving scratch'
    "SOURCE_FAULT=$SOURCE_FAULT" APP_FAULT=none)
  case "$SOURCE_FAULT" in
    home-absent | generic-absent | generic-host | generic-export-failure) ;;
    home-empty | generic-empty) source_env+=(HOME= USER= LOGNAME=) ;;
    home-explicit | generic-explicit) source_env+=(HOME=/home USER=operator LOGNAME=maintainer) ;;
    *) source_env+=(HOME=/home) ;;
  esac
  if [[ "$SOURCE_MODE" == silent ]]; then source_env+=(PHS_SILENT=1); fi
  if [[ "$SOURCE_FAULT" == retry ]]; then source_env+=(APP_FAULT=late-failure); fi
  if [[ "$SOURCE_FAULT" == tls-trust-error ]]; then source_env+=(APP_FAULT=tls-trust-error); fi
  if [[ "$SOURCE_FAULT" == generic-* ]]; then entry=/case/receiving-environment.sh; fi
  chroot "$c" /usr/bin/env -i "${source_env[@]}" bash "$entry" > "$c/source.log" 2>&1 || status=$?
  printf '%s\n' "$status" > "$c/source.status"

  if [[ "$SOURCE_MODE/$SOURCE_FAULT/$status" == silent/none/0 ]]; then
    failures=0
    mailpit_lifetime_cases > "$c/lifetime.log.summary" 2>&1
    printf '%s\n' "$failures" > "$c/lifetime.failures"
  fi

  if [[ "$SOURCE_FAULT/$status" == retry/124 ]]; then
    sha256sum "$c/local/sbin/update" > "$c/before-retry"
    cp -- "$c/state/mailpit" "$c/pending-before-retry"
    : > "$c/requests"
    # The same public frozen command runs in a new, clean shell. Release and
    # manager models still operate, but repository support is offline.
    invocation=0
    chroot "$c" /usr/bin/env -i PATH=/usr/bin:/bin HOME=/home TERM=dumb TMPDIR='/case/receiving scratch' \
      BASH_ENV=/case/models.sh MAILPIT_SOURCE_MODELS=1 SOURCE_FAULT=offline APP_FAULT=none \
      /usr/bin/update > "$c/retry.log" 2>&1 || invocation=$?
    printf '%s\n' "$invocation" > "$c/retry.status"
  fi
  readlink "$c/usr/bin/update" > "$c/alias"
  stat -c '%i:%a:%F' "$c/usr/bin/update" > "$c/alias-after"
}

if [[ ${1:-} == --child ]]; then
  mailpit_source_child
  exit
fi
if [[ ${1:-} == --lifetime ]]; then
  # Run in a fresh Bash: outer status capture must not suppress a plain caller's
  # strict-mode behavior inside the callback.
  mailpit_lifetime_callback "$2" "$3"
  exit
fi
systemd-detect-virt --vm --quiet
[[ $EUID == 0 ]]
: "${TMPDIR:?disk-backed TMPDIR required}"
case "$(findmnt -rn -T "$TMPDIR" -o FSTYPE)" in '' | tmpfs | ramfs) exit 1 ;; esac
[[ "$(realpath -e "$TMPDIR")" != /tmp && "$(realpath -e "$TMPDIR")" != /tmp/* ]]
work=$(mktemp -d "$TMPDIR/mailpit-source-update.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
failures=0
cases=0

mailpit_source_noop_markers() {
  local marker
  for marker in root/.mailpit home/.mailpit .mailpit; do
    if [[ -f "$c/$marker" ]]; then
      stat -c '%n %d:%i %a %u:%g' "$c/$marker"
      sha256sum "$c/$marker"
    else
      printf '%s absent\n' "$marker"
    fi
  done
}

source_receiving_manager_setup() {
  mkdir "$c/manager-bin"
  cat > "$c/manager-bin/systemctl" << 'MANAGER'
#!/bin/bash
[[ $# == 2 && "$PATH" == "$2" && ! -e "/proc/self/fd/$1" ]] || exit 97
printf 'closed\n' >> /case/manager-fd
MANAGER
  chmod 0755 "$c/manager-bin/systemctl"
}

mailpit_source_noop_setup() {
  cp "$c/home/.mailpit" "$c/root/.mailpit"
  if [[ "$fault" == home-explicit ]]; then
    printf '2.0.0\n' > "$c/home/.mailpit"
  else
    printf '2.0.0\n' > "$c/root/.mailpit"
  fi
  rm "$c/state/mailpit"
  mailpit_source_noop_markers > "$c/markers.before"
}

mailpit_source_noop_assert() {
  local expected_identity expected_entry owner
  case "$fault" in
    home-absent)
      expected_entry='unset|unset|unset'
      expected_identity='/root|root|root'
      ;;
    home-empty)
      expected_entry='||'
      expected_identity='/root|root|root'
      ;;
    home-explicit)
      expected_entry='/home|operator|maintainer'
      expected_identity=$expected_entry
      ;;
  esac
  check "$(cat "$c/entry-identity")" "$expected_entry" "$mode/$fault source entry identity"
  check "$(cat "$c/receiving-identity")" "$expected_identity"$'\n'"$expected_identity"$'\n'"$expected_identity" \
    "$mode/$fault receiving identity during load, publication and release selection"
  owner=$(head -n 1 "$c/receiving-owner")
  check "$(cat "$c/receiving-owner")" "$owner"$'\n'"$owner"$'\n'"$owner" \
    "$mode/$fault preserves exact PATH and lock key, FD and inode"
  check "$(cat "$c/manager-fd")" $'closed\nclosed\nclosed' "$mode/$fault actual wrapper closes the maintenance FD"
  check "$(cat "$c/order" "$c/downloads")" '' "$mode/$fault no release download or restart"
  check "$(cat "$c/smtp-checked")" $'0\n0' "$mode/$fault healthy no-op checks the same generation twice"
  check "$(grep -c '/releases/latest$' "$c/requests" || true)" 1 "$mode/$fault selects latest once"
  check "$(mailpit_source_noop_markers)" "$(cat "$c/markers.before")" "$mode/$fault keeps selected marker bytes and inode; no /.mailpit"
  check "$(stat -c '%u:%g:%a:%i' "$c/opt/mailpit/mailpit")" "$(cat "$c/old-executable")" "$mode/$fault preserves executable inode and mode"
  check "$("$c/opt/mailpit/mailpit")" old-mailpit "$mode/$fault preserves executable bytes"
  check "$(test -e "$c/state/mailpit" && printf retained || printf cleared)" cleared "$mode/$fault successful no-op retires pending"
  check "$(cat "$c/helper-lock-status")" $'75\n75' "$mode/$fault load and publication remain locked"
  check "$(stat -c '%u:%g %a' "$c/local/sbin/update")" '0:0 700' "$mode/$fault publishes the frozen command"
  check "$(cmp -s "$c/old-command" "$c/local/sbin/update" && printf unchanged || printf replaced)" replaced "$mode/$fault adopts the new command"
  if ((failures == before)); then printf 'PASS Mailpit receiving identity/no-op %s/%s\n' "$mode" "$fault"; fi
}

generic_source_environment_setup() {
  cat > "$c/receiving-environment.sh" << 'GENERIC'
APP=Receiving-Environment
var_cpu=1
var_ram=512
install_script() { return 88; }
update_script() {
  cleanup_lxc() { :; }
  source_receiving_context receiving-environment || return $?
  printf '%s\n' "$LXC_REQUIRED_CPU|$LXC_REQUIRED_RAM|$STD" > /case/hook-context
}
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id receiving-environment -- "$@"
GENERIC
  cat > "$c/host-model.sh" << 'HOST'
setup_script() { printf '%s|%s|%s|%s\n' "${HOME-unset}" "${USER-unset}" "${LOGNAME-unset}" "$PATH" > /case/host-setup; }
build_container() { printf '%s\n' "$*" > /case/host-build; }
complete_install() { printf 'complete\n' > /case/host-complete; }
HOST
}

generic_source_environment_assert() {
  local wanted='/root|root|root' std='' menu=yes
  if [[ "$fault" == generic-host ]]; then
    check "$(cat "$c/host-setup")" 'unset|unset|unset|/usr/bin:/bin' 'generic PVE setup preserves absent identity and creator PATH'
    check "$(cat "$c/host-build")" 'receiving-environment 1 512' 'generic PVE setup still reaches build with exact source and requirements'
    check "$(cat "$c/host-complete")" complete 'generic PVE setup still reaches completion'
    check "$(test -e "$c/receiving-owner" && printf reached || printf absent)" absent 'generic PVE setup does not enter the live hook'
  elif [[ "$fault" == generic-export-failure ]]; then
    check "$(find "$c" -maxdepth 1 \( -name menu -o -name profile -o -name hook-context \) -print)" '' \
      'generic receiving export failure stops before menu, profile or hook'
    check "$(test -e "$c/state/receiving-environment" && printf present || printf absent)" absent \
      'generic receiving export failure does not admit pending state'
  else
    if [[ "$fault" == generic-explicit ]]; then wanted='/home|operator|maintainer'; fi
    if [[ "$mode" == silent ]]; then
      std=silent
      menu=no
    fi
    check "$(cat "$c/receiving-identity")" "$wanted" "$mode/$fault generic hook identity without loader or publisher"
    check "$(cat "$c/manager-fd")" closed "$mode/$fault generic source keeps actual wrapper PATH and closes its FD for the manager"
    check "$(cat "$c/hook-context")" "1|512|$std" "$mode/$fault generic hook requirements and STD"
    check "$(test -s "$c/menu" && printf yes || printf no)" "$menu" "$mode/$fault generic receiving dispatch mode"
    check "$(test -e "$c/state/receiving-environment" && printf retained || printf cleared)" cleared "$mode/$fault generic success retires its pending flag"
  fi
  check "$(grep -c '^staged ' "$c/framework-requests" || true)" 0 "$mode/$fault no install helper fetch or publication"
  if ((failures == before)); then printf 'PASS generic receiving environment %s/%s\n' "$mode" "$fault"; fi
}

for spec in silent/none:0 menu/none:0 menu/retry:124 silent/unavailable:22 menu/transport-partial:18 silent/empty:1 menu/syntax:2 silent/stale:111 menu/missing-loader:65 menu/blocked-bootstrap:111 \
  silent/helper-previous:1 menu/helper-previous:1 silent/helper-comment:1 menu/helper-comment:1 silent/tls-trust-error:65 \
  silent/home-absent:0 menu/home-empty:0 silent/home-explicit:0 \
  silent/generic-absent:0 menu/generic-empty:0 menu/generic-explicit:0 menu/generic-host:0 menu/generic-export-failure:1; do
  mode=${spec%%/*}
  fault=${spec#*/}
  expected=${fault##*:}
  fault=${fault%:*}
  c="$work/$mode-$fault"
  mkdir -p "$c/"{bin-upper,bin-work,case,repo,opt/mailpit,local/sbin,state,home,root,etc/profile.d,etc/alternatives,payload,proc,dev,run/systemd/system,var/lib/scripts-underground/update-pending,usr/bin,usr/sbin,usr/lib,usr/lib64,usr/share,usr/local,'receiving scratch'}
  for name in bin sbin lib lib64; do ln -s "usr/$name" "$c/$name"; done
  cp -L /etc/os-release "$c/etc/os-release"
  export_id=$(sed -n 's/^ID=//p' "$c/etc/os-release")
  printf 'normal\n' > "$c/expected-pending"
  cp "$c/expected-pending" "$c/state/mailpit"
  printf '#!/bin/bash\nexit 11\n' > "$c/old-command"
  install -m 0700 "$c/old-command" "$c/local/sbin/update"
  case "$fault" in
    helper-previous)
      # Use an exact saved revision when available without requiring Git history
      # in ordinary fixture runs.
      if [[ -n ${LXC_UPDATE_PREVIOUS_INSTALL_HELPER:-} ]]; then
        cp -- "$LXC_UPDATE_PREVIOUS_INSTALL_HELPER" "$c/second-install.func"
      else
        sed 's/^svc_activation_probe_contents()/omitted_probe_contents()/' "$ROOT/misc/install.func" > "$c/second-install.func"
      fi
      ;;
    helper-comment)
      cp -- "$ROOT/misc/install.func" "$c/second-install.func"
      printf '\n# Different helper revision with identical capabilities.\n' >> "$c/second-install.func"
      grep -qx 'svc_activation_probe_contents() {' "$c/second-install.func"
      ;;
  esac
  printf 'keep\n' > "$c/receiving scratch/foreign"
  cat > "$c/etc/profile.d/test.sh" << 'PROFILE'
printf "profile\n" >> /case/profile
if [[ "$SOURCE_FAULT" == home-* || "$SOURCE_FAULT" == generic-* ]]; then
  export PATH="/case/manager-bin:/usr/local/bin:$PATH"
  printf '%s\n' "$PATH" > /case/profile-path
fi
if declare -F detect_os >/dev/null || { [[ "$SOURCE_FAULT" != stale ]] && declare -F svc_activation_probe_contents >/dev/null; }; then
  printf 'install helpers preloaded before live hook\n' >> /case/unexpected
fi
PROFILE
  printf 'printf "bootstrap IP load\\n" >> /case/bootstrap-ip\nLOCAL_IP=10.20.30.40\n' > "$c/run/local-ip.env"
  printf 'source /repo/tests/mailpit-source-update.test.sh\n' > "$c/models.sh"
  role=update variant=selected
  runtime_hooks_setup
  case "$fault" in
    home-*)
      source_receiving_manager_setup
      mailpit_source_noop_setup
      ;;
    generic-*)
      source_receiving_manager_setup
      generic_source_environment_setup
      ;;
  esac
  cases=$((cases + 1))
  before=$failures
  if ! SOURCE_MODE="$mode" SOURCE_FAULT="$fault" c="$c" \
    unshare --mount --net --propagation private bash "$0" --child > "$c/fixture.log" 2>&1; then
    cat "$c/fixture.log" >&2
    if [[ -f "$c/lifetime.log.summary" ]]; then cat "$c/lifetime.log.summary" >&2; fi
    if [[ -f "$c/lifetime.log" ]]; then cat "$c/lifetime.log" >&2; fi
    exit 1
  fi
  check "$(cat "$c/source.status")" "$expected" "$mode/$fault source status"
  if [[ "$fault" == generic-* ]]; then
    generic_source_environment_assert
    if ((failures > before)); then tail -15 "$c/source.log" >&2; fi
    continue
  fi
  if [[ "$mode/$fault" == silent/none ]]; then
    cat "$c/lifetime.log.summary"
    check "$(cat "$c/lifetime.failures")" 0 'published recipe preserves statuses and owns timed probe resources'
  fi
  check "$(cat "$c/alias")" /usr/local/sbin/update "$mode/$fault canonical alias"
  check "$(find "$c/receiving scratch" -maxdepth 1 -type d -name 'lxc-update-*' -print)" '' "$mode/$fault no abandoned framework caches"
  check "$(cat "$c/receiving scratch/foreign")" keep "$mode/$fault preserves unrelated scratch"
  check "$(test -e "$c/unexpected" && cat "$c/unexpected" || true)" '' "$mode/$fault no stale helper or early release effects"
  check "$(mailpit_saved_state)" "$(cat "$c/saved-state")" "$mode/$fault app settings/DB/unit unchanged"
  if [[ "$fault" != blocked-bootstrap ]]; then
    check "$(cat "$c/profile")" profile "$mode/$fault actual live profile with no install helpers preloaded"
    check "$(test -s "$c/menu" && printf yes || printf no)" "$([[ "$mode" == menu ]] && printf yes || printf no)" "$mode/$fault dispatch selects actual mode"
  fi
  if [[ "$fault" == home-* ]]; then
    mailpit_source_noop_assert
  elif [[ "$fault" == none || "$fault" == retry || "$fault" == tls-trust-error ]]; then
    check "$(stat -c '%u:%g %a' "$c/local/sbin/update")" '0:0 700' "$mode/$fault publishes guarded frozen updater"
    check "$(grep -cFx 'svc_activation_probe_contents() {' "$c/local/sbin/update" || true)" 1 "$mode/$fault frozen helper embedded"
    check "$(grep -Ec '^(load_lxc_update_helpers|mailpit_publish_source_updater)[[:space:]]*\(' "$c/local/sbin/update" || true)" 0 "$mode/$fault source-only functions excluded"
    check "$(test -s "$c/local/lib/mailpit-activation.py" && printf yes || printf no)" yes "$mode/$fault live hook writes checker"
    if [[ -s "$c/local/lib/mailpit-activation.py" ]]; then
      printf 'SOURCE_CHECKER %s/%s %s\n' "$mode" "$fault" "$(sha256sum < "$c/local/lib/mailpit-activation.py" | cut -d ' ' -f 1)"
    fi
    check "$(cat "$c/helper-lock-status")" $'75\n75' "$mode/$fault live load and publication run under the real maintenance lock"
    if [[ "$fault" == tls-trust-error ]]; then
      mailpit_assert_unpublished
      check "$(cat "$c/order" "$c/requests")" '' "$mode/$fault trust failure never selects a repair release"
      check "$(cmp -s "$c/expected-pending" "$c/state/mailpit" && printf unchanged || true)" unchanged "$mode/$fault retains exact pending bytes"
      check "$(grep -c 'Updated Mailpit\|HTTP/DB and SMTP verified' "$c/source.log" || true)" 0 "$mode/$fault trust failure emits no success"
      if ((failures > before)); then tail -15 "$c/source.log" >&2; fi
      continue
    fi
    std=''
    if [[ "$mode" == silent ]]; then std=silent; fi
    check "$(head -n 1 "$c/context")" "Mailpit|mailpit|1|512|/case/receiving scratch|$std|$export_id|apt|systemd" "$mode/$fault live identity/resource/TMPDIR/STD/OS context"
    check "$(head -n 2 "$c/order" | paste -sd ,)" download,restart "$mode/$fault deploys selected archive before restart"
    check "$(test -e "$c/state/mailpit" && printf retained || printf cleared)" cleared "$mode/$fault successful activation retires pending"
    if [[ "$fault" == retry ]]; then
      check "$(cmp -s "$c/expected-pending" "$c/pending-before-retry" && printf unchanged || true)" unchanged 'source failed activation retains exact normal pending bytes'
      check "$(grep -c 'Updated Mailpit\|HTTP/DB and SMTP verified' "$c/source.log" || true)" 0 'source failed activation emits no success'
      check "$(cat "$c/retry.status")" 0 'ordinary frozen offline-support retry succeeds'
      check "$(grep -c '^staged misc/install.func$' "$c/framework-requests" || true)" 2 'offline retry requests no framework bytes'
      check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/before-retry")" 'offline retry leaves frozen bytes unchanged'
      check "$(cat "$c/bootstrap-ip")" 'bootstrap IP load' 'only ordinary frozen initialization loads network context'
      check "$(grep -c 'Updated Mailpit' "$c/retry.log" || true)" 1 'offline retry reaches activation success'
      check "$(cat "$c/mailpit-controls")" $'restart mailpit\nrestart mailpit' 'source and ordinary retry each reach service restart'
    else
      check "$(test -e "$c/bootstrap-ip" && cat "$c/bootstrap-ip" || true)" '' "$mode/$fault source import does not run install bootstrap"
      check "$(grep -c 'Updated Mailpit' "$c/source.log" || true)" 1 "$mode/$fault live hook reaches activation success"
      check "$(cat "$c/smtp-checked")" $'0\n1' "$mode/$fault readiness receives the restarted generation"
    fi
  else
    check "$(cmp -s "$c/old-command" "$c/local/sbin/update" && printf unchanged || true)" unchanged "$mode/$fault contains no frozen cutover"
    check "$(cmp -s "$c/expected-pending" "$c/state/mailpit" && printf unchanged || true)" unchanged "$mode/$fault retains prior pending bytes"
    check "$(cat "$c/order" "$c/requests")" '' "$mode/$fault no release or restart"
    check "$(test -e "$c/local/lib/mailpit-activation.py" && printf present || true)" '' "$mode/$fault no checker publication"
    check "$(test -e "$c/packages" && cat "$c/packages" || true)" '' "$mode/$fault no package/bootstrap effects"
  fi
  if [[ "$fault" == helper-* ]]; then
    current_sha=$(sha256sum < "$ROOT/misc/install.func")
    second_sha=$(sha256sum < "$c/second-install.func")
    check "$(cat "$c/helper-sha256")" "$current_sha"$'\n'"$second_sha" "$mode/$fault two exact staged helper responses"
    check "$(cat "$c/helper-lock-status")" $'75\n75' "$mode/$fault both helper fetches hold maintenance ownership"
    check "$(cat "$c/alias-after")" "$(cat "$c/alias-before")" "$mode/$fault preserves alias inode and mode"
    if ((failures == before)); then
      printf 'PASS Mailpit staged helper binding %s/%s\n' "$mode" "$fault"
    else
      printf 'STAGED_HELPER_SHA256 %s/%s\n' "$mode" "$fault" >&2
      cat "$c/helper-sha256" >&2
    fi
  fi
  if ((failures > before)); then tail -15 "$c/source.log" >&2; fi
done
printf '%s real source-entry cases, %s failures\n' "$cases" "$failures"
[[ "$failures" == 0 ]]
