#!/usr/bin/env bash
# Production standalone lifecycle in private disk-backed fixture roots.
set -euo pipefail
python3 -B "$(dirname -- "${BASH_SOURCE[0]}")/lib/entrypoint.py" scrutiny-collector "$@" || exit $?
[[ "${SU_TEST_GUARD_ONLY:-0}" != 1 ]] || exit 0
systemd-detect-virt --vm --quiet || exit 65
: "${TMPDIR:?disk TMPDIR required}"
case "$(findmnt -rn -T "$TMPDIR" -o FSTYPE)" in '' | tmpfs | ramfs) exit 65 ;; esac
exec python3 -B "$(dirname -- "${BASH_SOURCE[0]}")/lib/scrutiny_collector_fixture.py"
