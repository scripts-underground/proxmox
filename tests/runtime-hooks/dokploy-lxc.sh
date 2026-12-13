#!/usr/bin/env bash
# shellcheck disable=SC2034
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/harness.sh"
app=dokploy
hook_paths=()
source "$ROOT/tests/lib/runtime-hooks/installer-transport-lxc.sh"
runtime_hooks_main "$@"
