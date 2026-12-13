#!/usr/bin/env bash
# Cold updater with native archive/publication; external default data stays intact.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/binary-persistence.sh"
app=hoodik
binary_repo=hudikhq/hoodik
binary_member=hoodik
binary_root=/opt/hoodik
binary_external_root=/opt/hoodik_data
binary_asset_prefix=hoodik-2.0.0-
binary_asset_suffix=.tar.gz
binary_working_directory=/opt/hoodik_data
binary_service_arguments='--data-dir "/opt/hoodik/operator data"'
binary_configuration=$'JWT_SECRET=operator-jwt-secret\nDATA_DIR="/opt/hoodik/operator data"\nSSL_KEY_FILE=/opt/hoodik/config/ssl/private.key\n'
binary_consumers+=(../hoodik_data/sqlite.db ../hoodik_data/hoodik.key.pem)
runtime_hooks_main "$@"
