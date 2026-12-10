#!/usr/bin/env bash
# The effecting Python class owns admission, including direct Python calls.
set -euo pipefail
if (($#)); then
  printf '%s\n' 'CONTEXT_REFUSED: unknown direct option' >&2
  exit 65
fi
exec python3 -B "$(dirname -- "${BASH_SOURCE[0]}")/proxmox-mcp.test.py" InstallerAdmissionTest InstallerTest
