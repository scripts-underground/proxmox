#!/usr/bin/env bash
# Actual selectors, providers/scanners and native Debian metadata. Only HTTP,
# package transactions, package database and service effects are modeled.
set -euo pipefail
python3 -B "$(dirname -- "${BASH_SOURCE[0]}")/lib/entrypoint.py" release-package-selection "$@" || exit $?
[[ "${SU_TEST_GUARD_ONLY:-0}" != 1 ]] || exit 0
systemd-detect-virt --vm --quiet || exit 65
: "${TMPDIR:?disk TMPDIR required}"
case "$(findmnt -rn -T "$TMPDIR" -o FSTYPE)" in '' | tmpfs | ramfs) exit 65 ;; esac
exec bash "$(dirname "${BASH_SOURCE[0]}")/lib/release-package-selection.fixture.sh"
