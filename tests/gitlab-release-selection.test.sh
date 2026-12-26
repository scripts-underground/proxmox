#!/usr/bin/env bash
# Actual GitLab request/selection/check/deploy helpers and native file/package
# consumers; only HTTP, DNS, dependency installation and package effects are models.
set -euo pipefail
python3 -B "$(dirname -- "${BASH_SOURCE[0]}")/lib/entrypoint.py" gitlab-release-selection "$@" || exit $?
[[ "${SU_TEST_GUARD_ONLY:-0}" != 1 ]] || exit 0
systemd-detect-virt --vm --quiet || exit 65
: "${TMPDIR:?disk TMPDIR required}"
case "$(findmnt -rn -T "$TMPDIR" -o FSTYPE)" in '' | tmpfs | ramfs) exit 65 ;; esac
exec bash "$(dirname "${BASH_SOURCE[0]}")/lib/gitlab-release-selection.fixture.sh"
