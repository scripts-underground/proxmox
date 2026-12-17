#!/usr/bin/env bash
# Fail real producer boundaries even when the public builder is conditional.
set -euo pipefail
systemd-detect-virt --vm --quiet || exit 1
: "${TMPDIR:?provide a disk-backed temporary directory}"
case "$(realpath -e "$TMPDIR")" in /tmp | /tmp/*) exit 1 ;; esac
case "$(findmnt -rn -T "$TMPDIR" -o FSTYPE)" in '' | tmpfs | ramfs) exit 1 ;; esac
ROOT=$(realpath "$(dirname "${BASH_SOURCE[0]}")/..")
if [[ "${1:-}" == --child ]]; then
  fault="$2" style="$3" c="$CASE_ROOT"
  source "$ROOT/misc/bundle.func"
  export APP=Writer NSAPP=writer REPO_BASE=offline SESSION_ID=writer CTID=2110
  export var_lxc_fixture_private=fixture-only-value
  export LXC_REQUIRED_CPU=0 LXC_REQUIRED_RAM=0
  msg_debug() { :; }
  msg_error() { printf '%s\n' "$*" >&2; }
  install_script() { :; }
  update_script() { :; }
  _framework_cache_ensure() {
    [[ "$fault" != missing ]] || rm -- "$TMPDIR/framework-writer/install.func"
    [[ "$fault" != hook ]] || unset -f install_script
  }
  cat() {
    [[ "$fault" != cat || "${1:-}" != */tools.func ]] || return 47
    command cat "$@"
  }
  mktemp() {
    local path
    [[ "$fault" != allocate ]] || return 49
    path=$(command mktemp "$@") || return $?
    printf '%s\n' "$path" > "$c/stage-path"
    if [[ "$fault" == write ]]; then
      rm -- "$path"
      ln -s /dev/full "$path"
    fi
    printf '%s\n' "$path"
  }
  printf() {
    [[ "$fault" != printf || "$1" != 'declare -- APP=%q\n' ]] || return 48
    [[ "$fault" != identity-printf || "$1" != 'declare -- LXC_SCRIPT_ID=%q\n' ]] || return 48
    [[ "$fault" != requirements-cpu-printf || "$1" != 'declare -- LXC_REQUIRED_CPU=%q\n' ]] || return 48
    [[ "$fault" != requirements-ram-printf || "$1" != 'declare -- LXC_REQUIRED_RAM=%q\n' ]] || return 48
    builtin printf "$@"
  }
  pct() {
    printf '%s\n' "$*" >> "$c/published"
    case "$1" in
      push)
        if [[ "$fault" == push ]]; then
          printf 'partial transport\n' > "$4"
          return 53
        fi
        cp -- "$3" "$4"
        ;;
      exec)
        shift 3
        case "$1:$fault" in mkdir:parent-failure) return 56 ;; chmod:chmod) return 54 ;; mv:publish) return 55 ;; esac
        if [[ "$1" == mktemp ]]; then
          local receiver
          receiver=$(command "$@") || return $?
          printf '%s\n' "$receiver" > "$c/receiver-stage"
          printf '%s\n' "$receiver"
        else
          command "$@"
        fi
        ;;
    esac
  }
  args=(install install_script "$c/destination" 0700 install_script)
  case "$fault" in parent-absent | parent-failure | parent-file) args[2]="$c/new parent/sbin/destination" ;; esac
  case "$fault" in
    identity | identity-printf) args=(update update_script "$c/destination" 0700 --script-id writer -- update_script) ;;
    identity-invalid) args=(update update_script "$c/destination" 0700 --script-id ../wrong -- update_script) ;;
    requirements | requirements-cpu-printf | requirements-ram-printf) args=(update update_script "$c/destination" 0700 --script-id writer -- --requirements 2 2048 -- update_script) ;;
    requirements-invalid) args=(update update_script "$c/destination" 0700 --requirements 2 2048 wrong update_script) ;;
  esac
  if [[ "$style" == conditional ]]; then
    # Every producer must check itself even when callers deliberately handle rc.
    if build_bundle "${args[@]}"; then
      exit 0
    else
      exit $?
    fi
  fi
  build_bundle "${args[@]}"
  exit 0
fi
work=$(mktemp -d "$TMPDIR/maintenance-writer.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
source "$ROOT/misc/bundle.func"
inventory=$(_framework_library_inventory lxc)
seed_cache() {
  local lib
  while read -r lib _; do
    case "$lib" in
      ssh-access.func) cp "$ROOT/misc/$lib" "$1/" ;;
      *) printf '# fixture library\n' > "$1/$lib" ;;
    esac
  done <<< "$inventory"
}
failures=0
check() {
  if [[ "$1" == "$2" ]]; then printf 'PASS %s\n' "$3"; else
    printf 'FAIL %s: expected <%s>, got <%s>\n' "$3" "$2" "$1" >&2
    failures=$((failures + 1))
  fi
}
for style in conditional plain; do
  for fault in allocate cat missing printf hook write push chmod publish none identity identity-printf identity-invalid requirements requirements-cpu-printf requirements-ram-printf requirements-invalid; do
    c="$work/$style-$fault"
    mkdir -p "$c/tmp/framework-writer"
    seed_cache "$c/tmp/framework-writer"
    printf 'previous valid command\n' > "$c/destination"
    cp "$c/destination" "$c/previous"
    rc=0
    TMPDIR="$c/tmp" CASE_ROOT="$c" bash "$0" --child "$fault" "$style" > "$c/output" 2>&1 || rc=$?
    expected=0
    [[ "$fault" != cat ]] || expected=47
    [[ "$fault" != printf ]] || expected=48
    [[ "$fault" != identity-printf ]] || expected=48
    [[ "$fault" != identity-invalid ]] || expected=65
    [[ "$fault" != requirements-cpu-printf && "$fault" != requirements-ram-printf ]] || expected=48
    [[ "$fault" != requirements-invalid ]] || expected=65
    [[ "$fault" != allocate ]] || expected=49
    [[ "$fault" != push ]] || expected=53
    [[ "$fault" != chmod ]] || expected=54
    [[ "$fault" != publish ]] || expected=55
    [[ "$fault" != missing && "$fault" != write && "$fault" != hook ]] || expected=1
    check "$rc" "$expected" "$style/$fault exact producer status"
    stage=''
    [[ ! -e "$c/stage-path" ]] || stage=$(cat "$c/stage-path")
    check "$(if [[ -e "$stage" || -L "$stage" ]]; then printf present; else printf absent; fi)" absent "$style/$fault owned private stage removed"
    if [[ "$fault" != none && "$fault" != identity && "$fault" != requirements && "$fault" != push && "$fault" != chmod && "$fault" != publish ]]; then
      check "$(test -e "$c/published" && printf reached || printf absent)" absent "$fault never publishes a partial bundle"
    fi
    if [[ "$fault" != none && "$fault" != identity && "$fault" != requirements ]]; then
      check "$(cmp -s "$c/previous" "$c/destination" && printf same || printf changed)" same "$style/$fault receiving previous command preserved"
      check "$(stat -c %a "$c/destination")" "$(stat -c %a "$c/previous")" "$style/$fault receiving previous mode preserved"
    else
      check "$(wc -l < "$c/published")" 5 'success prepares parent, stages, transports, sets mode and publishes'
      if [[ "$fault" == identity ]]; then
        check "$(grep -c '^declare -- LXC_SCRIPT_ID=writer$' "$c/destination")" 1 "$style exact checked update identity"
        check "$(grep -c "^declare -- LXC_REQUIRED_CPU=''$" "$c/destination")" 1 "$style omitted pair clears ambient CPU"
        check "$(grep -c "^declare -- LXC_REQUIRED_RAM=''$" "$c/destination")" 1 "$style omitted pair clears ambient RAM"
      fi
      if [[ "$fault" == requirements ]]; then
        check "$(grep -c '^declare -- LXC_REQUIRED_CPU=2$' "$c/destination")" 1 "$style exact checked update CPU"
        check "$(grep -c '^declare -- LXC_REQUIRED_RAM=2048$' "$c/destination")" 1 "$style exact checked update RAM"
      fi
    fi
    if [[ -f "$c/receiver-stage" ]]; then
      check "$(test -e "$(cat "$c/receiver-stage")" && printf present || printf absent)" absent "$style/$fault owned receiving stage removed"
    fi
  done
done
for fault in parent-absent parent-failure parent-file; do
  c="$work/$fault"
  mkdir -p "$c/tmp/framework-writer"
  seed_cache "$c/tmp/framework-writer"
  [[ "$fault" != parent-file ]] || printf 'operator file\n' > "$c/new parent"
  rc=0
  TMPDIR="$c/tmp" CASE_ROOT="$c" bash "$0" --child "$fault" conditional > "$c/output" 2>&1 || rc=$?
  case "$fault" in
    parent-absent)
      check "$rc" 0 'missing receiving parent is created before publication'
      check "$(test -s "$c/new parent/sbin/destination" && printf present || printf absent)" present 'complete command published under new parent'
      check "$(stat -c %a "$c/new parent/sbin/destination" 2> /dev/null || true)" 700 'new receiving command has requested mode'
      ;;
    parent-failure)
      check "$rc" 56 'receiving parent creation keeps exact failure status'
      check "$(test -e "$c/receiver-stage" && printf reached || printf absent)" absent 'failed parent creation precedes receiving allocation'
      ;;
    parent-file)
      check "$(test "$rc" -ne 0 && printf failed || printf success)" failed 'non-directory parent refuses publication'
      check "$(cat "$c/new parent")" 'operator file' 'non-directory parent bytes preserved'
      ;;
  esac
  stage=$(cat "$c/stage-path")
  check "$(test -e "$stage" && printf present || printf absent)" absent "$fault sender stage removed"
done

frozen_environment_cases() {
  local profile header expected_path=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
  for profile in lxc addon; do
    header="$work/$profile-header"
    _bundle_runtime_header "$profile" > "$header"
    cat >> "$header" << 'RECEIVING'
bash -c 'printf "%s|%s|%s|%s|%s" "$PATH" "$HOME" "$USER" "$LOGNAME" "${TMPDIR-unset}"'
RECEIVING
    local expected_tmp="$work/tmp"
    if [[ "$profile" == lxc ]]; then expected_tmp='unset'; fi
    check "$(env -i PATH=/bin TMPDIR="$work/tmp" /bin/bash "$header")" "$expected_path|/root|root|root|$expected_tmp" \
      "$profile self-contained frozen header defaults missing identity and resets PATH"
    check "$(env -i PATH=/bin TMPDIR="$work/tmp" HOME= USER= LOGNAME= /bin/bash "$header")" "$expected_path|/root|root|root|$expected_tmp" \
      "$profile self-contained frozen header defaults empty identity"
    check "$(env -i PATH=/bin TMPDIR="$work/tmp" HOME="$work/home" USER=operator LOGNAME=maintainer /bin/bash "$header")" \
      "$expected_path|$work/home|operator|maintainer|$expected_tmp" "$profile self-contained frozen header keeps explicit identity"
  done
}

frozen_environment_cases
printf '%s failure(s); actual writer, missing cache and ENOSPC sink; pct modeled\n' "$failures"
[[ "$failures" == 0 ]]
