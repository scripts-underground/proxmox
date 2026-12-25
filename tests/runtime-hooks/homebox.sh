#!/usr/bin/env bash
# Cold updater with native archive/publication and controlled executable consumers.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/binary-persistence.sh"
app=homebox
binary_repo=sysadminsmedia/homebox
binary_member=homebox
binary_root=/opt/homebox
binary_external_root=''
binary_asset_prefix=homebox_Linux_
binary_asset_suffix=.tar.gz
binary_working_directory=/opt/homebox
binary_service_arguments='--database-sqlite-path "operator data/database.sqlite"'
binary_configuration=$'HBOX_AUTH_API_KEY_PEPPER=operator-pepper\nHBOX_DATABASE_SQLITE_PATH="operator data/database.sqlite"\nHBOX_STORAGE_PREFIX_PATH="operator data"\n'
variants+=(checker-one checker22 malformed)
runtime_hooks_main "$@"
