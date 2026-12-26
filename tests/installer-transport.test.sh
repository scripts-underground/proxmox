#!/usr/bin/env bash
# Completed installer bytes and native interpreters in an admitted private namespace.
set -euo pipefail
python3 -B "$(dirname -- "${BASH_SOURCE[0]}")/lib/entrypoint.py" installer-transport "$@" || exit $?
[[ "${SU_TEST_GUARD_ONLY:-0}" != 1 ]] || exit 0
systemd-detect-virt --vm --quiet || exit 65
: "${TMPDIR:?disk-backed TMPDIR required}"
case "$(realpath -e "$TMPDIR")" in /tmp | /tmp/*) exit 65 ;; esac
case "$(findmnt -rn -T "$TMPDIR" -o FSTYPE)" in '' | tmpfs | ramfs) exit 65 ;; esac
exec unshare --mount --net --propagation private -- \
  python3 -B "$(dirname -- "${BASH_SOURCE[0]}")/lib/installer_transport_fixture.py"
