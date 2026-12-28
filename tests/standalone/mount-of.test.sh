#!/usr/bin/env bash
# The framework finds the mount behind a path without findmnt, which Alpine lacks, and
# never stages downloads in memory.
set -euo pipefail

ROOT=$(realpath "$(dirname "${BASH_SOURCE[0]}")/../..")
work=$(mktemp -d)
cleanup() {
  umount "$work/with a space" "$work/disk 1" "$work/back\\040slash" "$work/memory" 2> /dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT
# shellcheck source=/dev/null
source <(sed -n -e '/^_tools_mount_of() {/,/^}/p' -e '/^_tools_stage_dir() {/,/^}/p' "$ROOT/misc/tools.func")
msg_error() { printf '%s\n' "$*" >&2; }

check() {
  if [[ "$1" == "$2" ]]; then
    printf 'PASS %s\n' "$3"
  else
    printf 'FAIL %s expected <%s>, got <%s>\n' "$3" "$2" "$1" >&2
    exit 1
  fi
}

mkdir "$work/with a space" "$work/memory" "$work/memory-not" "$work/disk" "$work/disk 1" "$work/back\\040slash"
mount -t tmpfs none "$work/memory"
mkdir "$work/memory/inside"
mount --bind "$work/disk" "$work/with a space"
mount --bind "$work/disk 1" "$work/disk 1"
mount --bind "$work/disk" "$work/back\\040slash"
ln -s "$work/memory/inside" "$work/link"

for path in / /proc /dev/shm "$work" "$work/memory" "$work/memory/inside" "$work/memory-not" "$work/link" "$work/with a space" "$work/disk 1" "$work/back\\040slash"; do
  expected=$(findmnt -rn -T "$path" -o MAJ:MIN,FSROOT,TARGET,FSTYPE | tail -n 1)
  check "$(_tools_mount_of "$path")" "$expected" "the mount of ${path/"$work"/<work>}"
done
if _tools_mount_of "$work/absent/deeper" 2> /dev/null; then
  printf 'FAIL a missing path has a mount\n' >&2
  exit 1
fi

unset TMPDIR
findmnt() { return 127; }
stage=$(_tools_stage_dir probe "$work/memory" "$work/disk")
check "${stage%.*}" "$work/disk/probe" 'downloads are staged on disk, not in memory'
status=0
_tools_stage_dir probe "$work/memory" 2> /dev/null || status=$?
check "$status" 252 'no disk to stage on is an error'
