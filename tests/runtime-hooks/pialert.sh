#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/harness.sh"
app=pialert
hook_paths=(/opt/pialert app)
installer_role=update
installer_url=https://github.com/leiweibau/Pi.Alert/raw/main/install/pialert_update.sh
installer_args=(--lxc)
source "$ROOT/tests/lib/runtime-hooks/installer-command-lxc.sh"
runtime_hooks_installer_setup() { :; }
runtime_hooks_installer_assert() {
  check "$(grep -c '^ok Updated PiAlert$' "$c/output" || true)" "$([[ "$expected" == 0 ]] && printf 1 || printf 0)" "$app/$variant completion follows installer success only"
}
runtime_hooks_main "$@"
