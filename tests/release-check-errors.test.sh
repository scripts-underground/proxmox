#!/usr/bin/env bash
# Public checkers reserve status1 for a completed no-update comparison. HTTP,
# dependency and I/O faults are modeled; request/selection/checker owners are real.
set -euo pipefail

systemd-detect-virt --vm --quiet || exit 65
: "${TMPDIR:?disk TMPDIR required}"
# Legacy markers use /opt. Keep them in a private guest mount namespace, as in
# legacy-version-marker.test.sh; never rewrite the checker or its path logic.
if [[ "${RELEASE_CHECK_NS:-}" != 1 ]]; then
  exec env RELEASE_CHECK_NS=1 unshare -m bash "$0"
fi
ROOT=$(realpath "$(dirname "${BASH_SOURCE[0]}")/..")
work=$(mktemp -d "$TMPDIR/release-check-errors.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/opt" "$work/home"
mount --bind "$work/opt" /opt
source "$ROOT/misc/tools.func"
export HOME="$work/home" STD=''

msg_info() { :; }
msg_ok() { printf '%s\n' "$*" >> "$work/msgs"; }
msg_error() { printf '%s\n' "$*" >&2; }
msg_warn() { printf '%s\n' "$*" >&2; }
getent() { return "${DNS_RC:-0}"; }
sleep() { :; }
ensure_dependencies() {
  printf '%s\n' "$*" >> "$work/dependencies"
  return "${DEPENDENCY_RC:-0}"
}
curl() {
  local out='' url='' body
  while (($#)); do
    case "$1" in
      -o)
        out="$2"
        shift
        ;;
      https:*) url="$1" ;;
    esac
    shift
  done
  printf '%s\n' "$url" >> "$work/requests"
  case "$url" in
    *git/matching-refs/tags/*)
      body=$(command jq -cn --arg tag "$RAW_TAG" '[{ref:("refs/tags/"+$tag+"-rc1")},{ref:("refs/tags/"+$tag)}]')
      ;;
    *api.github.com*/tags\?*)
      body=$(command jq -cn --arg tag "$RAW_TAG" '[{name:($tag+"-rc1")},{name:$tag}]')
      ;;
    *codeberg.org*/releases | *gitlab.com*/releases\?*)
      body=$(command jq -cn --arg tag "$RAW_TAG" '[{tag_name:$tag,draft:false,prerelease:false}]')
      ;;
    */releases/latest | */releases/tags/* | *gitlab.com*/releases/*)
      body=$(command jq -cn --arg tag "$RAW_TAG" '{tag_name:$tag,draft:false,prerelease:false}')
      ;;
    *)
      printf 'Unexpected fixture URL: %s\n' "$url" >&2
      return 65
      ;;
  esac
  [[ "${MALFORMED:-0}" != 1 ]] || body='{"tag_name":null}'
  printf '%s\n' "$body" > "$out"
  printf 200
  # Even plausible completed-looking bytes cannot certify a failed transfer.
  return "${TRANSPORT_RC:-0}"
}
jq() {
  if [[ "${FUNCNAME[1]:-}" == "${JQ_OWNER:-}" && "${JQ_RC:-0}" != 0 ]]; then
    printf 'jq %s\n' "${FUNCNAME[1]}" >> "$work/faults"
    return "$JQ_RC"
  fi
  command jq "$@"
}
cat() {
  if [[ "${*: -1}" == "${READ_PATH:-}" && "${READ_RC:-0}" != 0 ]]; then
    printf 'read %s\n' "$READ_PATH" >> "$work/faults"
    return "$READ_RC"
  fi
  command cat "$@"
}
mktemp() {
  printf '%s\n' "${FUNCNAME[1]:-}" >> "$work/allocations"
  if [[ "${FUNCNAME[1]:-}" == "${ALLOC_OWNER:-}" && "${ALLOC_RC:-0}" != 0 ]]; then
    printf 'mktemp %s\n' "${FUNCNAME[1]}" >> "$work/faults"
    return "$ALLOC_RC"
  fi
  command mktemp "$@"
}
printf() {
  # Fail only the actual producer's output operation, not its body or status
  # translator. This also exercises failures before metadata allocation.
  if [[ "${FUNCNAME[1]:-}" == "${PRINT_OWNER:-}" && "${PRINT_RC:-0}" != 0 &&
    (-z "${PRINT_VALUE:-}" || "${2:-}" == "$PRINT_VALUE") ]]; then
    builtin printf 'printf %s\n' "${FUNCNAME[1]}" >> "$work/faults"
    return "$PRINT_RC"
  fi
  builtin printf "$@"
}
assert_equal() {
  if [[ "$1" != "$2" ]]; then
    printf 'FAIL %s: expected <%s>, got <%s>\n' "$3" "$2" "$1" >&2
    exit 1
  fi
}
reset_case() {
  rm -rf -- "${work:?}/home" "${work:?}/opt"/*
  mkdir -p "$work/home"
  : > "$work/requests"
  : > "$work/dependencies"
  : > "$work/allocations"
  : > "$work/msgs"
  : > "$work/faults"
  : > "$work/calls"
  unset UPDATE_FORCE var_appversion APP NSAPP APP_SLUG GITHUB_TOKEN var_github_token GITLAB_TOKEN
  DNS_RC=0 DEPENDENCY_RC=0 TRANSPORT_RC=0 MALFORMED=0
  JQ_OWNER='' JQ_RC=0 READ_PATH='' READ_RC=0 PRINT_OWNER='' PRINT_RC=0 PRINT_VALUE=''
  ALLOC_OWNER='' ALLOC_RC=0
  RAW_TAG=v2.0.0 CHECK_UPDATE_RELEASE=stale
}
check_outcome() {
  local checker="$1" expected="$2" selected="$3" rc
  shift 3
  if "$checker" "$@" > "$work/stdout" 2> "$work/stderr"; then
    rc=0
  else
    rc=$?
  fi
  assert_equal "$rc" "$expected" "$checker status"
  assert_equal "$CHECK_UPDATE_RELEASE" "$selected" "$checker selected raw tag or cleared stale value"
  assert_equal "$(< "$work/stdout")" '' "$checker diagnostics stay out of producer output"
  if [[ "$expected" != 0 && "$expected" != 1 ]]; then
    [[ -s "$work/stderr" ]]
    [[ "$(< "$work/msgs")" != *"No update available"* ]]
  fi
}

# All selector paths emit the selected raw identity once, retaining the output
# producer's exact status. Only public checkers assign a special meaning to1.
for selection in default explicit ambient dependency; do
  for status in 0 1 17 22; do
    reset_case
    APP='My App' var_appversion=version/4.2
    selected_app=MyApp
    request_args=()
    expected_version=latest
    case "$selection" in
      default) unset var_appversion ;;
      explicit)
        request_args=(version/7.1)
        expected_version=version/7.1
        ;;
      ambient) expected_version=version/4.2 ;;
      dependency) selected_app=dependency ;;
    esac
    PRINT_OWNER=_app_release_version PRINT_RC=$status
    if selected_version=$(_app_release_version "$selected_app" "${request_args[@]}"); then
      rc=0
    else
      rc=$?
    fi
    assert_equal "$rc" "$status" "direct $selection selector output status$status"
    if [[ "$status" == 0 ]]; then
      assert_equal "$selected_version" "$expected_version" "direct $selection raw selection"
      [[ ! -s "$work/faults" ]]
    else
      assert_equal "$selected_version" '' "direct $selection failed output is not a selected version"
      [[ -s "$work/faults" ]]
    fi
    assert_equal "$(< "$work/requests")" '' "direct $selection never requests metadata"
    assert_equal "$(< "$work/allocations")" '' "direct $selection never allocates metadata"
  done
done

# These are shell-semantics examples of the AST's admitted/rejected structures,
# not substitutes for the actual provider and cold-runner cases. A
# controlled checker result is intentional here; all scope/trap behavior is Bash.
release_shape_cases() (
  check_for_gh_release() {
    printf '%s|%s\n' "${UPDATE_FORCE-}" "${var_appversion-}" >> "$work/shape-inputs"
    CHECK_UPDATE_RELEASE=''
    [[ "$SHAPE_RC" != 0 ]] || CHECK_UPDATE_RELEASE=version/raw-2
    return "$SHAPE_RC"
  }
  shape_preserve_exit() {
    local status=$?
    trap - EXIT
    printf '%s\n' "$status" >> "$work/shape-traps"
    exit "$status"
  }
  shape_mask_exit() {
    local status=$?
    trap - EXIT
    printf '%s\n' "$status" >> "$work/shape-traps"
    exit 0
  }
  shape_block() {
    if check_for_gh_release app owner/repo; then
      printf '%s\n' "$CHECK_UPDATE_RELEASE" >> "$work/shape-selected"
    else
      local release_status=$?
      [[ "$release_status" == 1 ]] || return "$release_status"
      printf 'no-update\n' >> "$work/shape-selected"
      return 0
    fi
  }
  shape_direct() (
    # shellcheck disable=SC2064  # the trap body is selected now
    trap "$SHAPE_TRAP" EXIT
    if check_for_gh_release app owner/repo; then
      printf '%s\n' "$CHECK_UPDATE_RELEASE" >> "$work/shape-selected"
    else
      local release_status=$?
      [[ "$release_status" == 1 ]] || return "$release_status"
      printf 'no-update\n' >> "$work/shape-selected"
      return 0
    fi
  )
  shape_sole() {
    (
      # shellcheck disable=SC2064  # the trap body is selected now
      trap "$SHAPE_TRAP" EXIT
      if check_for_gh_release app owner/repo; then
        printf '%s\n' "$CHECK_UPDATE_RELEASE" >> "$work/shape-selected"
      else
        local release_status=$?
        [[ "$release_status" == 1 ]] || return "$release_status"
        printf 'no-update\n' >> "$work/shape-selected"
        return 0
      fi
    )
  }
  shape_nonterminal() {
    (
      # shellcheck disable=SC2064  # the trap body is selected now
      trap "$SHAPE_TRAP" EXIT
      if check_for_gh_release app owner/repo; then
        printf '%s\n' "$CHECK_UPDATE_RELEASE" >> "$work/shape-selected"
      else
        local release_status=$?
        [[ "$release_status" == 1 ]] || return "$release_status"
        printf 'no-update\n' >> "$work/shape-selected"
        return 0
      fi
    )
    printf 'later command\n' >> "$work/shape-after"
  }
  shape_scoped() {
    local companion_force=1
    if UPDATE_FORCE="$companion_force" var_appversion='' check_for_gh_release app owner/repo; then
      printf '%s\n' "$CHECK_UPDATE_RELEASE" >> "$work/shape-selected"
    else
      local release_status=$?
      [[ "$release_status" == 1 ]] || return "$release_status"
      printf 'no-update\n' >> "$work/shape-selected"
      return 0
    fi
  }
  local shape status expected selected rc SHAPE_RC SHAPE_TRAP=shape_preserve_exit
  for shape in shape_block shape_direct shape_sole shape_scoped; do
    for status in 0 1 17 22; do
      : > "$work/shape-inputs"
      : > "$work/shape-selected"
      : > "$work/shape-traps"
      UPDATE_FORCE=outer-force var_appversion=outer-pin CHECK_UPDATE_RELEASE=stale
      SHAPE_RC=$status
      if "$shape"; then rc=0; else rc=$?; fi
      expected=$status selected=''
      case "$status" in 0) selected=version/raw-2 ;; 1) expected=0 selected=no-update ;; esac
      assert_equal "$rc" "$expected" "$shape checker$status terminal result"
      assert_equal "$(< "$work/shape-selected")" "$selected" "$shape checker$status selected/no-update effects"
      assert_equal "$UPDATE_FORCE|$var_appversion" 'outer-force|outer-pin' "$shape checker inputs do not leak"
      if [[ "$shape" == shape_scoped ]]; then
        assert_equal "$(< "$work/shape-inputs")" '1|' 'checker sees both scoped inputs'
        [[ "$status" != 0 ]] || assert_equal "$CHECK_UPDATE_RELEASE" version/raw-2 'scoped input preserves raw output'
      else
        assert_equal "$(< "$work/shape-inputs")" 'outer-force|outer-pin' 'ordinary checker sees caller inputs'
      fi
      if [[ "$shape" == shape_direct || "$shape" == shape_sole ]]; then
        assert_equal "$(< "$work/shape-traps")" "$expected" "$shape recovery receives terminal status"
      fi
    done
  done
  for status in 17 22; do
    SHAPE_RC=$status
    for shape in shape_direct shape_sole; do
      : > "$work/shape-traps"
      : > "$work/shape-selected"
      SHAPE_TRAP=shape_mask_exit
      if "$shape"; then rc=0; else rc=$?; fi
      assert_equal "$rc" 0 "$shape masking trap is outside static proof"
      assert_equal "$(< "$work/shape-traps")" "$status" 'masking trap receives original error'
      assert_equal "$(< "$work/shape-selected")" '' 'masking trap did not run no-update path'
    done
    : > "$work/shape-traps"
    : > "$work/shape-after"
    SHAPE_TRAP=shape_preserve_exit
    if shape_nonterminal; then rc=0; else rc=$?; fi
    assert_equal "$(< "$work/shape-traps")" "$status" 'child trap preserved the checker error'
    assert_equal "$rc" 0 'nonterminal child is masked by the later command'
    assert_equal "$(< "$work/shape-after")" 'later command' 'nonterminal child did not return from outer hook'
  done
  printf 'PASS terminal carriers, scoped scalar inputs and static-proof counterexamples\n'
)
release_shape_cases

# Direct unit coverage of the returning-error classifier, not a model of it.
for status in 1 17 22 100 250 252; do
  expected=$status
  [[ "$status" != 1 ]] || expected=22
  if _release_check_failure "$status"; then rc=0; else rc=$?; fi
  assert_equal "$rc" "$expected" "failure classifier $status"
done

for checker in check_for_gh_release check_for_codeberg_release check_for_gl_release check_for_gh_tag; do
  for status in 1 17 22; do
    reset_case
    printf 1.0.0 > "$HOME/.myapp"
    TRANSPORT_RC=$status
    expected=$status
    [[ "$status" != 1 && "$checker" != check_for_codeberg_release ]] || expected=22
    check_outcome "$checker" "$expected" '' MyApp owner/app
    assert_equal "$(command cat "$HOME/.myapp")" 1.0.0 "$checker transport preserves marker"
    [[ -s "$work/requests" ]]
    printf 'PASS %s real request transport%s -> checker%s\n' "$checker" "$status" "$expected"

    reset_case
    DEPENDENCY_RC=$status
    expected=100
    if [[ "$checker" == check_for_codeberg_release ]]; then
      expected=$status
      [[ "$status" != 1 ]] || expected=22
    fi
    check_outcome "$checker" "$expected" '' MyApp owner/app
    assert_equal "$(< "$work/requests")" '' "$checker dependency failure prevents request"
    [[ -s "$work/dependencies" ]]

    reset_case
    PRINT_OWNER=_app_release_version PRINT_RC=$status
    expected=$status
    [[ "$status" != 1 ]] || expected=22
    check_outcome "$checker" "$expected" '' MyApp owner/app
    [[ -s "$work/faults" ]]
    assert_equal "$(< "$work/requests")" '' "$checker requested-version failure prevents request"

    reset_case
    APP=MyApp var_appversion=version/4.2
    printf 1.0.0 > "$HOME/.myapp"
    PRINT_OWNER=_app_release_version PRINT_RC=$status
    expected=$status
    [[ "$status" != 1 ]] || expected=22
    check_outcome "$checker" "$expected" '' MyApp owner/app
    [[ -s "$work/faults" ]]
    assert_equal "$(command cat "$HOME/.myapp")" 1.0.0 "$checker ambient-pin output failure preserves marker"
    assert_equal "$(< "$work/requests")" '' "$checker ambient-pin output failure prevents request"
    assert_equal "$(< "$work/allocations")" '' "$checker ambient-pin output failure prevents metadata allocation"
    assert_equal "$(< "$work/dependencies")" '' "$checker ambient-pin output failure prevents dependency work"

    reset_case
    printf v2.0.0 > "$HOME/.myapp"
    READ_PATH="$HOME/.myapp" READ_RC=$status
    check_outcome "$checker" 252 '' MyApp owner/app
    assert_equal "$(command cat "$HOME/.myapp")" v2.0.0 "$checker failed read preserves own marker"
    [[ -s "$work/faults" ]]

    reset_case
    case "$checker" in
      check_for_gh_tag) ALLOC_OWNER=get_latest_gh_tag ;;
      check_for_codeberg_release) ALLOC_OWNER=codeberg_api_call ;;
      *) ALLOC_OWNER=$checker ;;
    esac
    ALLOC_RC=$status
    check_outcome "$checker" 252 '' MyApp owner/app
    [[ -s "$work/faults" ]]
    assert_equal "$(< "$work/requests")" '' "$checker failed allocation prevents request"
  done

  reset_case
  MALFORMED=1
  expected=22
  [[ "$checker" != check_for_codeberg_release ]] || expected=250
  check_outcome "$checker" "$expected" '' MyApp owner/app

  reset_case
  check_outcome "$checker" 0 v2.0.0 MyApp owner/app
  printf 2.0.0 > "$HOME/.myapp"
  [[ "$checker" != check_for_gh_tag ]] || printf v2.0.0 > "$HOME/.myapp"
  CHECK_UPDATE_RELEASE=stale
  check_outcome "$checker" 1 '' MyApp owner/app
  UPDATE_FORCE=1
  check_outcome "$checker" 0 v2.0.0 MyApp owner/app
  printf 'PASS %s due, equality-only no-update and force\n' "$checker"
  if [[ "$checker" != check_for_gh_tag ]]; then
    unset UPDATE_FORCE
    check_outcome "$checker" 1 '' MyApp owner/app v2.0.0 'fixture pin'
    UPDATE_FORCE=1
    check_outcome "$checker" 0 v2.0.0 MyApp owner/app v2.0.0 'fixture pin'
    assert_equal "$(command cat "$HOME/.myapp")" 2.0.0 "$checker pinned comparison preserves marker"
  fi
done

# The Codeberg public extraction used to proceed with empty metadata under if.
# Existing GitHub/GitLab explicit metadata classifications stay250/22.
for checker in check_for_gh_release check_for_codeberg_release check_for_gl_release; do
  for status in 1 17 22; do
    reset_case
    JQ_OWNER=$checker JQ_RC=$status
    case "$checker" in
      check_for_gh_release) expected=250 ;;
      check_for_gl_release) expected=22 ;;
      *)
        expected=$status
        [[ "$status" != 1 ]] || expected=22
        ;;
    esac
    check_outcome "$checker" "$expected" '' MyApp owner/app
    [[ -s "$work/faults" ]]

    reset_case
    printf v2.0.0 > /opt/myapp_version.txt
    READ_PATH=/opt/myapp_version.txt READ_RC=$status
    check_outcome "$checker" 252 '' MyApp owner/app
    [[ ! -e "$HOME/.myapp" && -s "$work/faults" ]]
    assert_equal "$(command cat /opt/myapp_version.txt)" v2.0.0 "$checker failed legacy read preserves bytes"

    reset_case
    printf v2.0.0 > /opt/myapp_version.txt
    PRINT_OWNER=$checker PRINT_RC=$status PRINT_VALUE=2.0.0
    check_outcome "$checker" 252 '' MyApp owner/app
    [[ -s "$work/faults" ]]
    assert_equal "$(command cat /opt/myapp_version.txt)" v2.0.0 "$checker failed marker output preserves legacy bytes"
  done

  reset_case
  printf v2.0.0 > /opt/myapp_version.txt
  mkdir "$HOME/.myapp"
  printf keep > "$HOME/.myapp/existing"
  check_outcome "$checker" 252 '' MyApp owner/app
  assert_equal "$(command cat /opt/myapp_version.txt)" v2.0.0 "$checker failed migration preserves legacy bytes"
  assert_equal "$(command cat "$HOME/.myapp/existing")" keep "$checker failed migration preserves occupied path"

  reset_case
  printf v2.0.0 > /opt/myapp_version.txt
  check_outcome "$checker" 1 '' MyApp owner/app
  assert_equal "$(command cat "$HOME/.myapp")" 2.0.0 "$checker completed own-marker migration"
  printf 'PASS %s extraction, legacy read and publication outcomes\n' "$checker"
done

# Remaining direct GitLab producers preserve distinct statuses, mapping only1.
for owner in _gh_version_from_tag _gl_release_json; do
  for status in 1 17 22; do
    reset_case
    if [[ "$owner" == _gh_version_from_tag ]]; then
      PRINT_OWNER=$owner PRINT_RC=$status
    else
      JQ_OWNER=$owner JQ_RC=$status
    fi
    expected=$status
    [[ "$status" != 1 ]] || expected=22
    check_outcome check_for_gl_release "$expected" '' MyApp owner/app
    [[ -s "$work/faults" ]]
  done
done

for marker in current legacy; do
  for status in 1 17 22; do
    reset_case
    # The normalizer prints the stripped version, whichever spelling was stored.
    PRINT_OWNER=_gh_version_from_tag PRINT_RC=$status PRINT_VALUE=1.0.0
    if [[ "$marker" == current ]]; then
      printf 1.0.0 > "$HOME/.myapp"
    else
      printf v1.0.0 > /opt/myapp_version.txt
    fi
    expected=$status
    [[ "$status" != 1 ]] || expected=22
    check_outcome check_for_gl_release "$expected" '' MyApp owner/app
    [[ -s "$work/faults" ]]
    if [[ "$marker" == current ]]; then
      assert_equal "$(command cat "$HOME/.myapp")" 1.0.0 'GitLab failed normalization preserves current marker'
    else
      [[ ! -e "$HOME/.myapp" ]]
      assert_equal "$(command cat /opt/myapp_version.txt)" v1.0.0 'GitLab failed normalization preserves legacy marker'
    fi
  done
done

# Tag pins stay raw, apply only to the main app and skip latest/prefix lookup.
reset_case
APP=MyApp var_appversion=version/4.2
check_outcome check_for_gh_tag 0 version/4.2 MyApp owner/app v
assert_equal "$(< "$work/requests")" '' 'main-app tag pin bypasses enumeration'
printf version/4.2 > "$HOME/.myapp"
check_outcome check_for_gh_tag 1 '' MyApp owner/app v
check_outcome check_for_gh_tag 0 v2.0.0 dependency owner/dependency
[[ "$(< "$work/requests")" == *owner/dependency/tags\?* ]]
reset_case
RAW_TAG='v[2].3.4'
check_outcome check_for_gh_tag 0 'v[2].3.4' MyApp owner/app 'v[2].'
[[ "$(< "$work/requests")" == *'/git/matching-refs/tags/v%5B2%5D.'* ]]
reset_case
printf 2.0.0 > "$HOME/.myapp"
check_outcome check_for_gh_tag 0 v2.0.0 MyApp owner/app
printf 'PASS tag raw spelling, main-app pin isolation and literal latest prefix\n'

# Retain Forgejo/Readeck's original no-op/error consumer observations, now with
# their actual Codeberg checker/request owner rather than a checker-status stub.
# Full cold runner/pending/selected deployment coverage is owned by runtime hooks.
header_info() { :; }
check_container_storage() { :; }
check_container_resources() { :; }
systemctl() {
  printf 'unexpected service %s\n' "$*" >> "$work/calls"
  exit 90
}
for app in forgejo readeck; do
  sed -n '/^function update_script() {/,/^}/p' "$ROOT/scripts/lxc/$app.sh" > "$work/$app.sh"
  for outcome in error unchanged; do
    reset_case
    # shellcheck disable=SC2034 # read by the sourced update_script
    APP=$app
    mkdir -p "/opt/$app"
    printf 2.0.0 > "$HOME/.$app"
    [[ "$outcome" != error ]] || TRANSPORT_RC=1
    rc=0
    # shellcheck disable=SC1090 # generated per app above
    (source "$work/$app.sh" && update_script) || rc=$?
    [[ ! -s "$work/calls" && -s "$work/requests" ]]
    assert_equal "$(command cat "$HOME/.$app")" 2.0.0 "$app preserves marker"
    if [[ "$outcome" == error ]]; then
      [[ "$rc" == 22 ]]
      [[ "$(< "$work/msgs")" != *"No update required"* ]]
      printf 'PASS %s: real checker error22 exits22 without no-update or service effects\n' "$app"
    else
      [[ "$rc" == 0 ]]
      [[ "$(< "$work/msgs")" == *"No update required"* ]]
      printf 'PASS %s: real checker status1 reports no update and exits0\n' "$app"
    fi
  done
done
