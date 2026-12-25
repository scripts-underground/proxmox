#!/usr/bin/env bash
# Cold updater: databases, keys, logs and custom data paths survive.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/kept-state.sh"
app=cleanuparr
kept_root=/opt/cleanuparr
release_executable=/opt/cleanuparr/Cleanuparr
kept_paths=(config/cleanuparr.json config/cleanuparr.db config/users.db config/DataProtection-Keys/key.xml config/logs/cleanuparr-1.txt)
unshipped_paths=(custom-data/events.db custom-logs/cleanuparr-2.txt)
replaced_paths=(libe_sqlite3.so wwwroot/index.html)
release_components=(cleanuparr)
release_repos=(Cleanuparr/Cleanuparr)
release_providers=(gh)
release_tags=(v2.0.0)
case "$(uname -m)" in aarch64) release_assets=(Cleanuparr-2.0.0-linux-arm64.zip) ;; *) release_assets=(Cleanuparr-2.0.0-linux-amd64.zip) ;; esac
release_formats=(zip)
runtime_hooks_main "$@"
