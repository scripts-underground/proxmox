#!/usr/bin/env bash
# Actual utility owners in private disk-backed roots; PVE/package/dialog effects modeled.
set -euo pipefail
python3 -B "$(dirname -- "${BASH_SOURCE[0]}")/lib/entrypoint.py" pve-maintenance "$@" || exit $?
[[ "${SU_TEST_GUARD_ONLY:-0}" != 1 ]] || exit 0
systemd-detect-virt --vm --quiet || exit 65
: "${TMPDIR:?disk TMPDIR required}"
case "$(findmnt -rn -T "$TMPDIR" -o FSTYPE)" in '' | tmpfs | ramfs) exit 65 ;; esac
exec python3 -B "$(dirname -- "${BASH_SOURCE[0]}")/lib/pve_maintenance_fixture.py"
