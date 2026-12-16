#!/usr/bin/env bash
# The archive and release responses, account provisioning, service effects and
# a failed final rename are modeled. Cold hooks use the real release publisher.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/addon-release.sh"

app=mailpit
script_type=lxc
release_mode=prebuild
variants=(fresh fresh-arm64 fresh-custom-postfix fresh-postfix-failure selected no-update checker download publication force missing)
hook_paths=(/var/lib/mailpit mailpit-state)

runtime_hooks_variant() {
  case "$variant" in
    fresh-arm64 | fresh-custom-postfix) role=install ;;
    fresh-postfix-failure) role=install fault=postfix ;;
    checker) fault=checker ;;
    publication) fault=publication ;;
  esac
}

runtime_hooks_expected() {
  case "$variant" in
    checker) expected=17 ;;
    missing) expected=1 ;;
    fresh-postfix-failure) expected=53 ;;
    publication) expected=54 ;;
  esac
}

runtime_hooks_model() {
  addon_release_model
  local arch
  arch=$(cat "$c/architecture")
  release_asset="mailpit-linux-${arch}.tar.gz"
  # A cold pending retry is a new release-selection transaction.
  if [[ "$APP_FAULT" == none && -s "$c/failed-download" ]]; then
    mv "$c/requests" "$c/failed-requests"
    : > "$c/requests"
  fi
  dpkg() {
    if [[ "$*" == --print-architecture ]]; then
      cat "$c/architecture"
    else
      command dpkg "$@"
    fi
  }
  dpkg-query() {
    if [[ "${!#}" == postfix ]]; then
      [[ -f "$c/postfix-interfaces" ]] || return 1
      printf 'installed'
    else
      command dpkg-query "$@"
    fi
  }
  postconf() { cat "$c/postfix-interfaces"; }
  curl_download() {
    printf 'download\n' >> "$c/order"
    if [[ "$APP_FAULT" == download ]]; then
      printf '%s\n' "$2" > "$c/failed-download"
      return 22
    fi
    addon_release_download "$@"
  }
  mv() {
    if [[ "$APP_FAULT" == publication && "$#" == 4 && "$3" == /opt/mailpit/.gh-binary.*/new && "$4" == /opt/mailpit/mailpit ]]; then
      printf '%s\n' "$4" > "$c/failed-publication"
      return 54
    fi
    command mv "$@"
  }
  systemctl() {
    printf '%s\n' "$1" >> "$c/order"
    if [[ "${!#}" == postfix.service ]]; then
      printf '%s\n' "$*" >> "$c/postfix-actions"
      [[ "$APP_FAULT" != postfix ]] || return 53
    else
      printf '%s\n' "$*" >> "$c/services"
      if [[ "$1" == restart ]]; then
        printf '%s %s\n' "$(/opt/mailpit/mailpit)" "$(< "$HOME/.mailpit")" >> "$c/restart-release"
      fi
    fi
  }
  id() {
    if [[ "$*" == '-u mailpit' ]]; then
      [[ -s "$c/account" ]] || return 1
      printf '105\n'
    else
      command id "$@"
    fi
  }
  useradd() { printf '%s\n' "$*" > "$c/account"; }
  install() {
    if [[ "$*" == *'-o mailpit -g mailpit'* ]]; then
      printf '%s\n' "$*" > "$c/state-install"
      command install -d -m 0750 "$c/mailpit-state" "$c/mailpit-state/tmp"
    else
      command install "$@"
    fi
  }
}

runtime_hooks_setup() {
  local arch=amd64
  [[ "$variant" != fresh-arm64 ]] || arch=arm64
  printf '%s\n' "$arch" > "$c/architecture"
  : > "$c/requests"
  : > "$c/downloads"
  : > "$c/failed-download"
  : > "$c/order"
  : > "$c/postfix-actions"
  : > "$c/restart-release"
  case "$variant" in
    fresh | fresh-postfix-failure) printf 'loopback-only\n' > "$c/postfix-interfaces" ;;
    fresh-custom-postfix) printf 'all\n' > "$c/postfix-interfaces" ;;
  esac
  printf '#!/bin/sh\nprintf "new-mailpit\\n"\n' > "$c/payload/mailpit"
  chmod 0755 "$c/payload/mailpit"
  [[ "$role" == update ]] || return 0

  mkdir -p "$c/etc/mailpit" "$c/mailpit-state/tmp" "$c/etc/systemd/system/mailpit.service.d"
  printf 'MP_UI_BIND_ADDR=0.0.0.0:8080\nMP_SMTP_BIND_ADDR=0.0.0.0:2525\nMP_LABEL="Operator inbox"\n' > "$c/etc/mailpit/mailpit.env"
  printf 'existing-unit\n' > "$c/etc/systemd/system/mailpit.service"
  printf '[Service]\nEnvironment=OPERATOR_SETTING=kept\n' > "$c/etc/systemd/system/mailpit.service.d/operator.conf"
  printf 'existing database\n' > "$c/mailpit-state/mailpit.db"
  chmod 0600 "$c/etc/mailpit/mailpit.env" "$c/etc/systemd/system/mailpit.service.d/operator.conf" "$c/mailpit-state/mailpit.db"
  printf '#!/bin/sh\nprintf "old-mailpit\\n"\n' > "$c/opt/mailpit/mailpit"
  chmod 0755 "$c/opt/mailpit/mailpit"
  stat -c '%u:%g:%a:%i' "$c/opt/mailpit/mailpit" > "$c/old-executable"
  mailpit_saved_state > "$c/saved-state"
  case "$variant" in
    no-update | force) printf '2.0.0\n' > "$c/home/.mailpit" ;;
    *) printf '1.0.0\n' > "$c/home/.mailpit" ;;
  esac
  if [[ "$variant" == force ]]; then printf 'interrupted same-version update\n' > "$c/state/mailpit"; fi
  if [[ "$variant" == missing ]]; then mv "$c/opt/mailpit" "$c/absent-mailpit"; fi
}

mailpit_saved_state() {
  local path
  for path in "$c/etc/mailpit/mailpit.env" "$c/etc/systemd/system/mailpit.service" \
    "$c/etc/systemd/system/mailpit.service.d/operator.conf" "$c/mailpit-state/mailpit.db"; do
    stat -c '%a %u:%g %i' "$path"
    sha256sum "$path"
  done
}

mailpit_assert_install() {
  local config=$c/etc/mailpit/mailpit.env unit=$c/etc/systemd/system/mailpit.service property
  check "$(cat "$c/account")" "--system --user-group --home-dir $c/mailpit-state --shell /usr/sbin/nologin mailpit" 'Mailpit creates its system account'
  check "$(cat "$c/state-install")" "-d -m 0750 -o mailpit -g mailpit $c/mailpit-state $c/mailpit-state/tmp" 'Mailpit gives its account writable state and scratch'
  check "$(stat -c '%u:%g %a' "$config")" '0:0 640' 'Mailpit fresh environment file has root ownership and private mode'
  for property in "MP_DATABASE=$c/mailpit-state/mailpit.db" MP_UI_BIND_ADDR=0.0.0.0:80 \
    MP_SMTP_BIND_ADDR=0.0.0.0:25 MP_DISABLE_VERSION_CHECK=true; do
    check "$(grep -Fx "$property" "$config" || true)" "$property" "Mailpit sets $property"
  done
  for property in User=mailpit Group=mailpit "WorkingDirectory=$c/mailpit-state" \
    "Environment=TMPDIR=$c/mailpit-state/tmp" "EnvironmentFile=$config" ExecStart=/opt/mailpit/mailpit \
    AmbientCapabilities=CAP_NET_BIND_SERVICE CapabilityBoundingSet=CAP_NET_BIND_SERVICE; do
    check "$(grep -Fx "$property" "$unit" || true)" "$property" "Mailpit unit sets $property"
  done
  case "$variant" in
    fresh)
      check "$(cat "$c/postfix-actions")" 'disable --now postfix.service' 'Mailpit takes over SMTP from stock Postfix'
      check "$(cat "$c/order")" $'download\ndisable\nenable' 'Mailpit starts only after release download and SMTP handoff'
      check "$(cat "$c/services")" 'enable -q --now mailpit' 'Mailpit enables and starts after install'
      ;;
    fresh-postfix-failure)
      check "$(cat "$c/order")" $'download\ndisable' 'Mailpit does not attempt to start after a failed SMTP handoff'
      check "$(cat "$c/services")" '' 'Mailpit leaves its service stopped after SMTP handoff failure'
      ;;
    *)
      check "$(cat "$c/postfix-actions")" '' 'Mailpit does not change absent or custom Postfix'
      check "$(cat "$c/order")" $'download\nenable' 'Mailpit starts only after release download'
      ;;
  esac
}

mailpit_assert_deployed() {
  check "$("$c/opt/mailpit/mailpit")" new-mailpit "Mailpit $variant publishes the executable"
  check "$(cat "$c/downloads")" "https://fixture.invalid/v2.0.0/mailpit-linux-$(cat "$c/architecture").tar.gz" "Mailpit $variant deploys the expected tag and architecture"
  check "$(cat "$c/home/.mailpit")" 2.0.0 "Mailpit $variant advances its release marker"
}

mailpit_assert_unpublished() {
  check "$(cat "$c/services")" '' "Mailpit $variant failure leaves the service untouched"
  check "$("$c/opt/mailpit/mailpit")" old-mailpit "Mailpit $variant failure preserves the previous binary"
  check "$(stat -c '%u:%g:%a:%i' "$c/opt/mailpit/mailpit")" "$(cat "$c/old-executable")" "Mailpit $variant failure retains the executable inode and permissions"
  check "$(cat "$c/home/.mailpit")" 1.0.0 "Mailpit $variant failure does not advance the marker"
}

mailpit_assert_restart() {
  check "$(cat "$c/services")" 'restart mailpit' "Mailpit $variant only restarts the service"
  check "$(cat "$c/restart-release")" 'new-mailpit 2.0.0' "Mailpit $variant restart sees the published executable and marker"
}

runtime_hooks_assert() {
  if [[ "$role" == install ]]; then
    mailpit_assert_install
    mailpit_assert_deployed
    return
  fi
  check "$(mailpit_saved_state)" "$(cat "$c/saved-state")" "Mailpit $variant retains configuration, data, unit and drop-in metadata"
  check "$(cat "$c/postfix-actions")" '' "Mailpit $variant does not modify Postfix on update"
  case "$variant" in
    checker | no-update | missing)
      check "$(cat "$c/downloads")" '' "Mailpit $variant does not download code"
      check "$(cat "$c/services")" '' "Mailpit $variant does not touch services"
      ;;
    download)
      mailpit_assert_unpublished
      check "$(cat "$c/failed-download")" 'https://fixture.invalid/v2.0.0/mailpit-linux-amd64.tar.gz' 'Mailpit download failure used the checked raw tag'
      ;;
    publication)
      mailpit_assert_unpublished
      check "$(cat "$c/failed-publication")" '/opt/mailpit/mailpit' 'Mailpit reaches the final publication rename'
      ;;
    selected | force)
      mailpit_assert_deployed
      mailpit_assert_restart
      check "$(cat "$c/order")" $'download\nrestart' "Mailpit $variant only affects the service after deployment"
      check "$(grep -c '/releases/latest$' "$c/requests" || true)" 1 "Mailpit $variant resolves latest once"
      check "$(grep -c '/releases/tags/v2.0.0$' "$c/requests" || true)" 1 "Mailpit $variant requests the checked raw tag"
      ;;
  esac
}

runtime_hooks_retry_needed() { [[ "$variant" == download ]]; }
runtime_hooks_retry_assert() {
  mailpit_assert_deployed
  mailpit_assert_restart
  check "$(mailpit_saved_state)" "$(cat "$c/saved-state")" 'Mailpit retry retains all operator state'
  check "$(cat "$c/order")" $'download\ndownload\nrestart' 'Mailpit retry restarts only after successful deployment'
}

runtime_hooks_main "$@"
