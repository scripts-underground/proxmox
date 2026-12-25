#!/usr/bin/env bash
# Cold updater: the database, settings and books inside the install survive.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/kept-state.sh"
app=kavita
kept_root=/opt/Kavita
release_executable=/opt/Kavita/Kavita
kept_paths=(config/appsettings.json config/kavita.db config/kavita.db-wal config/covers/series.png)
unshipped_paths=(books/library/volume.epub wwwroot/custom.css)
replaced_paths=(Kavita.Server.dll wwwroot/index.html I18N/en.json)
release_components=(kavita)
release_repos=(Kareadita/Kavita)
release_providers=(gh)
release_tags=(v2.0.0)
case "$(uname -m)" in aarch64) release_assets=(kavita-linux-arm64.tar.gz) ;; *) release_assets=(kavita-linux-x64.tar.gz) ;; esac
release_formats=(prebuild)
runtime_hooks_main "$@"
