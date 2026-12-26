#!/usr/bin/env bash
# Cold updater on an older Node.js: replacing Node.js never takes the proxy down, also
# when the release check that follows fails or finds nothing new.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/release-outcomes.sh"
app=nginxproxymanager
hook_paths=(/lib/systemd lib/systemd)
release_components=(openresty nginxproxymanager)
release_repos=(openresty/openresty NginxProxyManager/nginx-proxy-manager)
release_providers=(gh gh)
release_tags=(v2.0.0 v2.0.0)
release_assets=(openresty-2.0.0.tar.gz source.tar.gz)
release_formats=(prebuild tarball)
variants=(no-update checker17)

runtime_hooks_model() {
  release_outcomes_model
  node() { printf 'v20.0.0\n'; }
  dpkg() { return 1; }
  apt() { printf '%s\n' "$*" >> "$c/packages"; }
  setup_nodejs() { printf 'node %s\n' "$NODE_VERSION" >> "$c/packages"; }
}
runtime_hooks_setup() {
  release_outcomes_setup
  : > "$c/packages"
  mkdir -p "$c/lib/systemd/system"
  printf '[Service]\n' > "$c/lib/systemd/system/npm.service"
}
runtime_hooks_assert() {
  check "$(head -n 1 "$c/packages")" 'purge -y nodejs npm' "$app/$mode/$variant old Node.js removed"
  check "$(grep -c '^node 22$' "$c/packages" || true)" 1 "$app/$mode/$variant new Node.js installed"
  check "$(cat "$c/services")" '' "$app/$mode/$variant proxy keeps running"
}
# A retry would build OpenResty; only the failed attempt is of interest here.
runtime_hooks_retry_needed() { return 1; }
runtime_hooks_main "$@"
