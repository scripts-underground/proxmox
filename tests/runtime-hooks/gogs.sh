#!/usr/bin/env bash
# Cold native archive publication with controlled readers, not Gogs config parsing.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/binary-persistence.sh"
app=gogs
binary_repo=gogs/gogs
binary_service=gogs
binary_archive_format=tar.gz
binary_archive_wrapper=gogs
binary_asset_amd64=amd64
binary_asset_arm64=arm64
binary_member=gogs
binary_root=/opt/gogs
binary_external_root=''
binary_asset_prefix=gogs_2.0.0_linux_
binary_asset_suffix=.tar.gz
binary_working_directory=/opt/gogs
binary_service_arguments=web
binary_configuration=$'operator-owned extra .env sentinel, not native Gogs configuration\n'
binary_extra_paths=(
  custom/conf/app.ini
  custom/conf/auth.d/operator.conf
  data/gogs.db
  data/gogs.db-wal
  data/gogs.db-shm
  data/repositories/operator.git/HEAD
  data/avatars/operator.png
  data/repo-avatars/operator.png
  data/attachments/operator.bin
  data/lfs-objects/operator.bin
  data/lfs-objects/tmp/operator.part
  data/tmp/uploads/operator.part
  data/sessions/a/b/ab-operator
  data/ssh/gogs.rsa
  log/gogs.log
  log/xorm.log
  log/hooks/operator.log
  custom/public/css/operator.css
  custom/templates/home.tmpl
  public/css/operator.css
  templates/home.tmpl
  'operator config/app.ini'
  'operator repositories/project.git/HEAD'
  'operator data/gogs.db'
  'operator data/gogs.db-wal'
  'operator data/gogs.db-shm'
  'operator data/avatars/operator.png'
  'operator data/repo-avatars/operator.png'
  'operator data/attachments/operator.bin'
  'operator data/lfs/operator.bin'
  'operator data/lfs-tmp/operator.part'
  'operator data/uploads/operator.part'
  'operator sessions/a/b/ab-operator'
  'operator logs/gogs.log'
  'operator custom/public/css/operator.css'
  'operator custom/templates/home.tmpl'
  'operator disk/public/css/operator.css'
  'operator disk/templates/home.tmpl'
)
runtime_hooks_main "$@"
