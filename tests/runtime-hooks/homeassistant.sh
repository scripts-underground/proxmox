#!/usr/bin/env bash
# shellcheck disable=SC2034
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/harness.sh"
app=homeassistant
hook_paths=(/var/lib/docker/volumes/hass_config/_data hass)
source "$ROOT/tests/lib/runtime-hooks/homeassistant-transport.sh"
runtime_hooks_main "$@"
