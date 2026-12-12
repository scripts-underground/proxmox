#!/usr/bin/env bash
# The real inherited ERR trap must not add bytes to a producer's data stream.
set -e
ROOT=$(realpath "$(dirname "${BASH_SOURCE[0]}")/..")

producer() {
  printf '%s\n' 'first record' 'second record'
  case "$failure" in
    grep) grep -Fxq missing <<< present ;;
    false) false ;;
    exit-2) bash -c 'exit 2' ;;
  esac
}

local_capture() {
  local x
  # Observe the assigned value on exit without guarding the assignment.
  trap 'printf "%s\n" "$x"' EXIT
  x=$(producer)
}

run_subject() {
  local helpers=$1 capture=$2 failure=$3
  unset CTID INSTALL_LOG CONTAINER_INSTALLING DEBUG_LOGFILE _UPDATE_CLEANUP _UPDATE_PENDING_FLAG
  # shellcheck disable=SC2034 # Consumed by the sourced framework.
  BUILD_LOG="$HOME/build.log" SILENT_LOGFILE="$HOME/build.log"
  printf 'synthetic build log record\n' > "$HOME/build.log"
  if [[ $helpers == core ]]; then
    # shellcheck source=/dev/null
    source "$ROOT/misc/core.func"
    load_functions
    stop_spinner() { :; }
  fi
  # shellcheck source=/dev/null
  source "$ROOT/misc/error_handler.func"
  catch_errors
  case "$capture" in
    mapfile)
      mapfile -t data < <(producer)
      printf '%s\n' "${data[@]}"
      ;;
    readarray)
      readarray -t data < <(producer)
      printf '%s\n' "${data[@]}"
      ;;
    while-read)
      while IFS= read -r line; do printf '%s\n' "$line"; done < <(producer)
      ;;
    assignment)
      trap 'printf "%s\n" "$x"' EXIT
      x=$(producer)
      ;;
    local-assignment) local_capture ;;
    top-level)
      producer
      printf 'unexpected continuation\n'
      ;;
    cleanup)
      CTID=123
      pct() {
        [[ $# == 2 && $1 == status && $2 == "$CTID" ]] && return 0
        printf '%s\n' "$*" >> "$HOME/pct-unexpected"
        return 1
      }
      producer
      ;;
    guarded) producer || true ;;
  esac
}

if [[ ${1:-} == --subject ]]; then
  shift
  run_subject "$@"
  exit
fi

: "${TMPDIR:?provide a disk-backed fixture directory}"
case "$(realpath -e "$TMPDIR")" in /tmp | /tmp/*) exit 1 ;; esac
case "$(findmnt -rn -T "$TMPDIR" -o FSTYPE)" in '' | tmpfs | ramfs) exit 1 ;; esac
work=$(mktemp -d "$TMPDIR/err-handler-stderr.XXXXXX")
trap 'rm -rf "$work"' EXIT
printf '%s\n' 'first record' 'second record' > "$work/expected"

check() {
  local helpers=$1 capture=$2 failure=$3 expected_rc=$4 status=$5 rc=0 ok=0
  env -i PATH="$PATH" HOME="$work" TMPDIR="$work" bash "$0" --subject "$helpers" "$capture" "$failure" \
    < /dev/null > "$work/stdout" 2> "$work/stderr" || rc=$?
  [[ $rc == "$expected_rc" ]] || ok=1
  cmp -s "$work/expected" "$work/stdout" || ok=1
  if [[ $status == 0 ]]; then
    [[ ! -s $work/stderr ]] || ok=1
  else
    grep -Fq "exit code $status (" "$work/stderr" || ok=1
    grep -Fq 'synthetic build log record' "$work/stderr" || ok=1
    grep -Fq 'Full log:' "$work/stderr" || ok=1
  fi
  if ((ok)); then
    printf 'FAIL %s/%s/%s: exit %s (expected %s)\n' "$helpers" "$capture" "$failure" "$rc" "$expected_rc" >&2
    diff -u "$work/expected" "$work/stdout" >&2 || true
    cat "$work/stderr" >&2
    return 1
  fi
  printf 'PASS %s/%s/%s\n' "$helpers" "$capture" "$failure"
}

check_cleanup_prompt() {
  local mode=$1 rc=0 ok=0
  local prompt='Remove broken container 123? (Y/n) [auto-remove in 60s]: '
  local subject='exec bash "$SUBJECT" --subject fallback cleanup false < "$HOME/answer" > "$HOME/stdout" 2> "$HOME/stderr"'
  local -a runner
  case "$mode" in
    tty) runner=(script -q -e -c "$subject" /dev/null) ;;
    no-tty) runner=(setsid -w bash -c "$subject") ;;
  esac
  printf 'n\n' > "$work/answer"
  printf '%s' "$prompt" > "$work/prompt"
  # A separate stdin proves the handler still reads the answer from stdin, not /dev/tty.
  env -i PATH="$PATH" HOME="$work" TMPDIR="$work" SUBJECT="$(realpath "$0")" "${runner[@]}" \
    < /dev/null > "$work/terminal" || rc=$?
  [[ $rc == 1 && ! -e $work/pct-unexpected ]] || ok=1
  cmp -s "$work/expected" "$work/stdout" || ok=1
  grep -Fq 'exit code 1 (' "$work/stderr" || ok=1
  grep -Fq 'Container 123 kept for debugging' "$work/stderr" || ok=1
  if [[ $mode == tty ]]; then
    cmp -s "$work/prompt" "$work/terminal" || ok=1
    ! grep -Fq "$prompt" "$work/stderr" || ok=1
  else
    [[ ! -s $work/terminal ]] || ok=1
    grep -Fq "$prompt" "$work/stderr" || ok=1
    ! grep -Fq '/dev/tty' "$work/stderr" || ok=1
  fi
  if ((ok)); then
    printf 'FAIL cleanup/%s: exit %s (expected 1)\n' "$mode" "$rc" >&2
    printf 'Terminal: %q\n' "$(cat "$work/terminal")" >&2
    cat "$work/stderr" >&2
    return 1
  fi
  printf 'PASS cleanup/%s\n' "$mode"
}

failed=0
for helpers in core fallback; do
  for failure in grep false exit-2; do
    status=1
    [[ $failure != exit-2 ]] || status=2
    for capture in mapfile readarray while-read; do
      check "$helpers" "$capture" "$failure" 0 "$status" || failed=1
    done
    for capture in assignment local-assignment top-level; do
      check "$helpers" "$capture" "$failure" "$status" "$status" || failed=1
    done
    check "$helpers" guarded "$failure" 0 0 || failed=1
  done
done
check_cleanup_prompt tty || failed=1
check_cleanup_prompt no-tty || failed=1
exit "$failed"
