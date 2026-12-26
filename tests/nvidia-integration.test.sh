#!/usr/bin/env bash
# NVIDIA passthrough through Proxmox VE's own configuration code, so it needs a PVE guest.
set -euo pipefail
python3 -B "$(dirname -- "${BASH_SOURCE[0]}")/lib/entrypoint.py" nvidia-integration "$@" || exit $?
[[ "${SU_TEST_GUARD_ONLY:-0}" != 1 ]] || exit 0
systemd-detect-virt --vm --quiet || exit 65
: "${TMPDIR:?disk TMPDIR required}"
case "$(realpath -e "$TMPDIR")" in /tmp | /tmp/*) exit 65 ;; esac
case "$(findmnt -rn -T "$TMPDIR" -o FSTYPE)" in '' | tmpfs | ramfs) exit 65 ;; esac
ROOT=$(realpath "$(dirname -- "${BASH_SOURCE[0]}")/..")
exec python3 -B "$ROOT/tests/lib/nvidia_integration_fixture.py" "$ROOT"
