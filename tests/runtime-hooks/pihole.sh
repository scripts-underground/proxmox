#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/harness.sh"
app=pihole
hook_paths=(/etc/pihole app)
installer_role=install
installer_url=https://install.pi-hole.net
installer_args=(--unattended)
source "$ROOT/tests/lib/runtime-hooks/installer-command-lxc.sh"
runtime_hooks_installer_setup() {
  printf 'WEBTHEME=original\n' > "$c/app/setupVars.conf"
}
runtime_hooks_installer_assert() {
  check "$(cat "$c/app/setupVars.conf")" "$([[ "$expected" == 0 ]] && printf 'WEBTHEME=Pi-hole Dark' || printf 'WEBTHEME=original')" "$app/$variant web setup follows installer success only"
}
runtime_hooks_main "$@"
