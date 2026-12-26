#!/usr/bin/env bash
# Runs one group of the guest suites in the started guest, each through tests/run.
#
#     tests/guest-suites/run.sh <group> <evidence-dir>
#
# "tests/vm-installs/proxmox.sh suites" starts the guest and then this, on the machine
# around the guest, with "guest" as the command that runs something in it. suites.py
# has the groups. Like tests/ci it reports every suite and never stops at a failure.
set -euo pipefail

GROUP=$1 EVIDENCE=$2
HERE=$(realpath "$(dirname "${BASH_SOURCE[0]}")")
IN_GUEST=/root/checkout/tests/guest-suites
# Not below the evidence, which is uploaded: the copies hold cookies and passwords.
PRESERVED=$(mktemp -d "${RUNNER_TEMP:-/var/tmp}/preserved.XXXXXX")

# in_guest <command> [argument ...]: standard input reaches the command.
in_guest() {
  guest "$(printf '%q ' "$@")"
}

context() {
  in_guest python3 -B "$IN_GUEST/context.py" "$@"
}

# preserve <suite> <mode>
# A suite that made a container ends with status 75 and keeps it, stopped, until its
# evidence is outside. This copies the evidence here, checks the copy, tells the guest
# and lets the suite's own code remove the container.
preserve() {
  local archive=$PRESERVED/$1-$2.tar
  context evidence "$1" "$2" < /dev/null > "$archive" || return
  python3 -B "$HERE/preserve.py" "$archive" > "$archive.acknowledgement" || return
  context accept "$1" "$2" < "$archive.acknowledgement" || return
  in_guest bash "$IN_GUEST/guest.sh" finalize "$1" "$2" < /dev/null
}

run_suite() {
  local suite=$1 mode=$2 status=0
  local log=$EVIDENCE/$suite-$mode.log
  in_guest bash "$IN_GUEST/guest.sh" run "$suite" "$mode" < /dev/null > "$log" 2>&1 || status=$?
  if ((status == 75)); then
    status=0
    preserve "$suite" "$mode" >> "$log" 2>&1 || status=$?
  fi
  if ((status == 0)); then
    printf 'PASS %s/%s\n' "$suite" "$mode"
    return
  fi
  failed+=("$suite/$mode")
  # A suite may only name the log that it kept in the guest.
  context explain "$suite" "$mode" < /dev/null >> "$log" 2>&1 || true
  printf '::group::FAIL %s/%s (status %s)\n' "$suite" "$mode" "$status"
  # Native suites print whole archives as one line. The file has them in full.
  cut -c 1-2000 "$log"
  printf '::endgroup::\n'
  in_guest bash "$IN_GUEST/guest.sh" records "$suite" "$mode" < /dev/null > "$EVIDENCE/$suite-$mode-records.tar.gz" ||
    printf 'The records of %s/%s could not be copied\n' "$suite" "$mode"
}

suites=$(python3 -B "$HERE/suites.py" list "$GROUP")
if [[ -n "${GITHUB_TOKEN:-}" ]]; then
  guest 'umask 077 && cat > /root/github-token' <<< "$GITHUB_TOKEN"
fi
in_guest bash "$IN_GUEST/guest.sh" prepare "$GROUP" "${GITHUB_REPOSITORY:-none}" "${GITHUB_RUN_ID:-none}" \
  "${GITHUB_RUN_ATTEMPT:-none}" "${GITHUB_SHA:-none}" < /dev/null

failed=()
while read -r suite mode; do
  run_suite "$suite" "$mode"
done <<< "$suites"

python3 -B "$HERE/suites.py" not-run
printf 'Failed: %s\n' "$([[ ${#failed[@]} == 0 ]] && echo none || (
  IFS=,
  echo "${failed[*]}"
))"
[[ ${#failed[@]} == 0 ]]
