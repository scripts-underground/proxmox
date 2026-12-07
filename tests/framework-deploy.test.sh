#!/usr/bin/env bash
# Settings-to-create fixture: production owners, recording host/PVE boundaries.
set -euo pipefail
ROOT=$(realpath "$(dirname "${BASH_SOURCE[0]}")/..")
: "${TMPDIR:?provide disk-backed TMPDIR inside the assigned guest}"
case "$(realpath -e "$TMPDIR")" in /tmp | /tmp/*) exit 1 ;; esac
case "$(findmnt -rn -T "$TMPDIR" -o FSTYPE)" in '' | tmpfs | ramfs) exit 1 ;; esac
[[ "${SU_TEST_GUARD_ONLY:-0}" != 1 ]] || exit 0
python3 -B "$ROOT/tests/lib/framework_deploy_cases.py"
