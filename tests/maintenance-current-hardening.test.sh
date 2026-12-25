#!/usr/bin/env bash
# Cold generated commands and real provider/archive/backup consumers. Release
# transport, package/build tools and service control are explicitly modeled.
set -euo pipefail
python3 -B "$(dirname -- "${BASH_SOURCE[0]}")/lib/entrypoint.py" maintenance-current-hardening "$@" || exit $?
[[ "${SU_TEST_GUARD_ONLY:-0}" != 1 ]] || exit 0
systemd-detect-virt --vm --quiet || exit 65
: "${TMPDIR:?disk TMPDIR required}"
case "$(findmnt -rn -T "$TMPDIR" -o FSTYPE)" in '' | tmpfs | ramfs) exit 65 ;; esac
ROOT=$(realpath "$(dirname "${BASH_SOURCE[0]}")/..")
exec python3 -B "$ROOT/tests/lib/maintenance_current_hardening_fixture.py" "$ROOT"
