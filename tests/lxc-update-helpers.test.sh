#!/usr/bin/env bash
# Test the named loader with real bundle inventory and install helpers.
# Transport, failing commands and bootstrap-effect boundaries are modeled.
# shellcheck disable=SC2034
set -euo pipefail
systemd-detect-virt --vm --quiet
: "${TMPDIR:?disk-backed TMPDIR required}"
case "$(findmnt -rn -T "$TMPDIR" -o FSTYPE)" in '' | tmpfs | ramfs) exit 1 ;; esac
[[ "$(realpath -e "$TMPDIR")" != /tmp && "$(realpath -e "$TMPDIR")" != /tmp/* ]]
ROOT=$(realpath "$(dirname "${BASH_SOURCE[0]}")/..")
source "$ROOT/misc/bundle.func"
work=$(mktemp -d "$TMPDIR/lxc-update-helpers-test.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

loader_context() {
  printf '%s\n' "$-" "$SHELLOPTS" "$BASHOPTS"
  trap -p
  declare -p PATH STD APP NSAPP LXC_REQUIRED_CPU LXC_REQUIRED_RAM _lxc_resource_admission \
    _APP_MAINTENANCE_FD _APP_MAINTENANCE_KEY _UPDATE_PENDING_FLAG _UPDATE_CLEANUP UPDATE_FORCE FORCE_DEPLOY \
    REPO_BASE TMPDIR var_lxc_tmpdir _INSTALL_DEFER_BOOTSTRAP ID VERSION_ID
}

loader_case() (
  local style=$1 fault=$2 expected=$3 c="$work/$1-$2" rc=0 digest='' expected_digest
  local -a args=(digest)
  mkdir -p -- "$c/current root" "$c/other root" || return $?
  export TMPDIR="$c/current root" REPO_BASE="file://$ROOT"
  printf 'foreign\n' > "$TMPDIR/foreign"
  STD=quiet APP='Loader sample' NSAPP=loader-sample LXC_REQUIRED_CPU=3 LXC_REQUIRED_RAM=768
  _lxc_resource_admission=(3 768 4 1024) _APP_MAINTENANCE_FD=12 _APP_MAINTENANCE_KEY=loader-sample _UPDATE_CLEANUP=1
  _UPDATE_PENDING_FLAG="$c/pending" UPDATE_FORCE=1 FORCE_DEPLOY=1
  printf 'normal\n' > "$_UPDATE_PENDING_FLAG"
  var_lxc_tmpdir="$c/other root" _INSTALL_DEFER_BOOTSTRAP=prior ID=ambient VERSION_ID=ambient
  export PATH="$c/wrappers:$PATH"
  case "$fault" in
    identity-empty) export HOME='' USER='' LOGNAME='' ;;
    identity-explicit) export HOME="$c/current root" USER=operator LOGNAME=maintainer ;;
    identity-absent | output-*) unset HOME USER LOGNAME ;;
    export-identity)
      unset HOME USER LOGNAME
      readonly HOME
      ;;
  esac
  trap ':' EXIT ERR HUP
  load_functions() { printf 'load_functions\n' >> "$c/bootstrap"; }
  catch_errors() { printf 'catch_errors\n' >> "$c/bootstrap"; }
  get_lxc_ip() { printf 'get_lxc_ip\n' >> "$c/bootstrap"; }
  mktemp() {
    printf 'allocate\n' > "$c/allocation"
    if [[ "$fault" == allocate ]]; then return 53; fi
    command mktemp "$@"
  }
  sha256sum() {
    case "$fault" in
      digest-failed) return 58 ;;
      digest-empty) return 0 ;;
    esac
    command sha256sum
  }
  curl() {
    local out=${!#} url=$4
    [[ "$out" == "$TMPDIR"/lxc-update-helpers.*/* ]] || return 55
    printf '%s\n' "${url##*/}" >> "$c/fetches"
    if [[ "$url" == */install.func ]]; then
      case "$fault" in
        identity-*)
          # The first import sees the exported identity, before staged code runs.
          bash -c 'printf "%s|%s|%s\n" "${HOME-unset}" "${USER-unset}" "${LOGNAME-unset}"' > "$c/fetch-identity"
          ;;
        missing) return 22 ;;
        partial | partial-cleanup)
          head -c 4096 "$ROOT/misc/install.func" > "$out"
          return 18
          ;;
        empty)
          : > "$out"
          return 0
          ;;
        syntax)
          {
            cat "$ROOT/misc/install.func"
            printf '\nif\n'
          } > "$out"
          return 0
          ;;
        stale)
          sed 's/^svc_activation_probe_contents()/omitted_probe_contents()/' "$ROOT/misc/install.func" > "$out"
          return 0
          ;;
        truncated)
          sed '/^os_info() {/,$d' "$ROOT/misc/install.func" > "$out"
          return 0
          ;;
        import)
          {
            cat "$ROOT/misc/install.func"
            printf '\nreturn 56\n'
          } > "$out"
          return 0
          ;;
        os-query)
          {
            cat "$ROOT/misc/install.func"
            printf '\ndetect_os() { return 59; }\n'
          } > "$out"
          return 0
          ;;
      esac
    fi
    command curl "$@"
  }
  rm() {
    [[ "${!#}" == "$TMPDIR"/lxc-update-helpers.* ]] || return 55
    printf '%s\n' "${!#}" > "$c/cleanup"
    command rm "$@" || return $?
    if [[ "$fault" == cleanup || "$fault" == partial-cleanup ]]; then return 57; fi
  }
  if [[ "$fault" == stale || "$fault" == success ]]; then
    svc_activation_probe_contents() { printf 'stale emitter\n'; }
  fi
  case "$fault" in
    output-missing) args=() ;;
    output-extra) args=(digest extra) ;;
    output-invalid) args=('digest[0]') ;;
    output-collision) args=(_luh_digest) ;;
  esac
  loader_context > "$c/context.before" || return $?
  if [[ "$style" == plain ]]; then
    # For nonzero plain cases observe the real errexit result in a child.
    load_lxc_update_helpers "${args[@]}" > "$c/stdout"
  else
    load_lxc_update_helpers "${args[@]}" > "$c/stdout" || rc=$?
  fi
  [[ "$rc" == "$expected" ]] || return 81
  [[ ! -s "$c/stdout" ]] || return 88
  loader_context > "$c/context.after" || return $?
  cmp "$c/context.before" "$c/context.after" || return $?
  [[ ! -e "$c/bootstrap" && $(< "$_UPDATE_PENDING_FLAG") == normal ]] || return 82
  if [[ "$fault" == output-* || "$fault" == export-identity ]]; then
    [[ ! -e "$c/allocation" && ! -v HOME && ! -v USER && ! -v LOGNAME ]] || return 91
  fi
  if [[ "$fault" == allocate || "$fault" == output-* || "$fault" == export-identity ]]; then
    [[ ! -e "$c/fetches" && ! -e "$c/cleanup" ]] || return 83
  else
    [[ -s "$c/cleanup" && ! -e $(< "$c/cleanup") ]] || return 83
  fi
  [[ $(< "$TMPDIR/foreign") == foreign ]] || return 84
  if [[ "$fault" == identity-* ]]; then
    local want='/root|root|root' actual
    if [[ "$fault" == identity-explicit ]]; then want="$c/current root|operator|maintainer"; fi
    actual="${HOME-unset}|${USER-unset}|${LOGNAME-unset}"
    if [[ "$actual" != "$want" || $(< "$c/fetch-identity") != "$want" ]]; then
      printf 'Expected identity <%s>; at fetch <%s>; after import <%s>\n' "$want" "$(< "$c/fetch-identity")" "$actual" >&2
      return 92
    fi
  fi
  if [[ "$fault" == success || "$fault" == identity-* ]]; then
    expected_digest=$(command sha256sum < "$ROOT/misc/install.func") || return $?
    [[ "$digest" == "${expected_digest%% *}" ]] || return 89
    [[ $(wc -l < "$c/fetches") == 6 ]] || return 85
    [[ "$OS_TYPE" == debian && "$PKG_MANAGER" == apt && "$INIT_SYSTEM" == systemd ]] || return 86
    svc_activation_probe_contents > "$c/emission" || return $?
    grep -qx '# End svc_activation_probe_contents' "$c/emission" || return $?
  elif [[ -n "$digest" ]]; then
    return 89
  fi
  if [[ "$fault" == digest-* ]] && declare -F detect_os > /dev/null; then return 90; fi
  if [[ "$fault" == stale ]] && declare -F svc_activation_probe_contents > /dev/null; then return 87; fi
)

if [[ ${1:-} == --plain ]]; then
  loader_case plain "$2" "$3"
  exit
fi

failures=0
cases=0
for style in plain conditional; do
  for spec in success:0 allocate:53 missing:22 partial:18 empty:1 syntax:2 stale:111 truncated:111 import:56 os-query:59 cleanup:57 partial-cleanup:18 \
    digest-failed:58 digest-empty:1 output-missing:65 output-extra:65 output-invalid:65 output-collision:65 \
    identity-absent:0 identity-empty:0 identity-explicit:0 export-identity:1; do
    fault=${spec%:*}
    expected=${spec#*:}
    rc=0
    if [[ "$style" == plain ]]; then
      bash "$0" --plain "$fault" "$expected" > "$work/$style-$fault.log" 2>&1 || rc=$?
      wanted=$expected
    else
      loader_case conditional "$fault" "$expected" > "$work/$style-$fault.log" 2>&1 || rc=$?
      wanted=0
    fi
    cases=$((cases + 1))
    if [[ "$rc" == "$wanted" ]]; then
      printf 'PASS load_lxc_update_helpers %s/%s status %s\n' "$style" "$fault" "$expected"
    else
      printf 'FAIL load_lxc_update_helpers %s/%s: expected %s, got %s\n' "$style" "$fault" "$wanted" "$rc" >&2
      cat "$work/$style-$fault.log" >&2
      failures=$((failures + 1))
    fi
  done
done
printf '%s named loader cases, %s failures\n' "$cases" "$failures"
[[ "$failures" == 0 ]]
