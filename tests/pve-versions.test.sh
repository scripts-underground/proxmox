#!/usr/bin/env bash
# Exercise both version gates without performing any post-install routines.
set -euo pipefail
ROOT=$(realpath "$(dirname "${BASH_SOURCE[0]}")/..")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

post_install=$ROOT/scripts/pve/post-pve-install.sh
[[ $(tail -n 1 "$post_install") == main ]]
sed '$d' "$post_install" > "$work/post-install.sh"

run_case() {
  bash -euo pipefail -c '
    root=$1
    pve_output=$3
    pveversion() { printf "%s\n" "$pve_output"; }

    case $4 in
      pve_supported_major | pve_check)
        source "$root/misc/core.func"
        "$4"
        ;;
      post-install)
        REPO_BASE=fixture
        curl() {
          local url=${*: -1}
          case $url in
            fixture/misc/bootstrap/pve | fixture/misc/core.func | fixture/misc/error_handler.func)
              cat "$root/${url#fixture/}"
              ;;
            *) return 1 ;;
          esac
        }
        source "$2"
        start_routines_8() { printf "REACHED 8\n"; }
        start_routines_9() { printf "REACHED 9\n"; }
        main <<< y
        ;;
    esac
  ' bash "$ROOT" "$work/post-install.sh" "$1" "$2"
}

failed=0
for entry in '8.0:8' '8.4:8' '8.10:8' '9.0:9' '9.1:9' '9.3:9' '9.3.1:9' '9.3.1-1:9' '9.10:9' \
  '7.4:refused' '10.0:refused' 'garbage:refused' '9.3garbage:refused'; do
  version=${entry%:*}
  expected=${entry#*:}
  if [[ $version == garbage ]]; then
    pve_output=garbage
  else
    pve_output="pve-manager/$version/1234567890abcdef (running kernel: 6.14.8-2-pve)"
  fi

  for consumer in pve_supported_major pve_check post-install; do
    status=0
    output=$(run_case "$pve_output" "$consumer" 2>&1) || status=$?
    if [[ $expected == refused && $status == 1 && $output != *'REACHED '* &&
      $output == *'Supported versions: 8.x and 9.x.'* ]] ||
      { [[ $expected != refused && $status == 0 ]] &&
        { [[ $consumer == pve_supported_major && $output == "$expected" ]] ||
          [[ $consumer == pve_check && -z $output ]] ||
          [[ $consumer == post-install && $output == *"REACHED $expected" ]]; }; }; then
      printf 'PASS %s: %s -> %s\n' "$consumer" "$version" "$expected"
    else
      printf 'FAIL %s: %s expected %s (exit %s)\n%s\n' "$consumer" "$version" "$expected" "$status" "$output" >&2
      failed=1
    fi
  done
done
exit "$failed"
