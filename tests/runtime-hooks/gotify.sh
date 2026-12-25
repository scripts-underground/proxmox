#!/usr/bin/env bash
# Cold native ZIP publication with controlled consumers, not Gotify config parsing.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/binary-persistence.sh"
app=gotify
binary_repo=gotify/server
binary_service=gotify
binary_archive_format=zip
binary_asset_amd64=amd64
binary_asset_arm64=arm64
binary_member="gotify-linux-$(binary_persistence_asset_arch)"
binary_root=/opt/gotify
binary_external_root=''
binary_asset_prefix=gotify-linux-
binary_asset_suffix=.zip
binary_working_directory=/opt/gotify
binary_service_arguments=''
binary_configuration=$'operator-owned extra .env sentinel, not native Gotify configuration\n'
binary_extra_paths=(data/gotify.db data/gotify.db-wal data/gotify.db-shm 'data/images/operator image.png' data/plugins/operator.so data/certs/acme.cache config.yml gotify-server.env 'custom state/gotify.db' 'custom state/gotify.db-wal' 'custom state/gotify.db-shm' 'custom state/operator settings.env')
variants+=(checker-one checker22 malformed)
runtime_hooks_main "$@"
