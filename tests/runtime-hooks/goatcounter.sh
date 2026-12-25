#!/usr/bin/env bash
# Run the cold hooks and real release, gzip publication and pending providers.
# Model the package, account, entropy, native CLI, network and systemd edges.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/harness.sh"

app=goatcounter
script_type=lxc
variants=(fresh fresh-domain-arm64 fresh-ipv6 fresh-unsafe-domain fresh-entropy fresh-db-error
  selected selected-arm64 no-update checker download decode publication restart force
  missing-binary missing-config missing-unit missing-state)
hook_paths=(/var/lib/goatcounter goatcounter-state)
fixture_password=GoatCounterFixtureSecret

runtime_hooks_variant() {
  case "$variant" in
    fresh-*) role=install fault=${variant#fresh-} ;;
    checker | decode | publication | restart) fault=$variant ;;
  esac
}

runtime_hooks_expected() {
  case "$variant" in
    fresh-ipv6 | fresh-unsafe-domain) expected=65 ;;
    fresh-entropy) expected=42 ;;
    fresh-db-error) expected=44 ;;
    checker) expected=17 ;;
    decode) expected=251 ;;
    publication) expected=252 ;;
    restart) expected=53 ;;
    missing-*) expected=1 ;;
  esac
}

goatcounter_release_http() {
  [[ "$APP_FAULT" != checker ]] || return 17
  local out='' format='' url='' tag
  while (($#)); do
    case "$1" in
      -o)
        out=$2
        shift
        ;;
      -w)
        format=$2
        shift
        ;;
      https:*) url=$1 ;;
    esac
    shift
  done
  printf '%s\n' "$url" >> "$c/requests"
  case "$url" in
    */arp242/goatcounter/releases/latest)
      tag=v2.7.0
      [[ $(grep -c '/releases/latest$' "$c/requests") == 1 ]] || tag=v9.0.0
      ;;
    */arp242/goatcounter/releases/tags/*) tag=${url##*/} ;;
    *) return 65 ;;
  esac
  jq -n --arg tag "$tag" \
    '{tag_name:$tag,assets:[("goatcounter-"+$tag+"-linux-amd64-extra.gz"),
      ("goatcounter-"+$tag+"-linux-amd64.gz"), ("goatcounter-"+$tag+"-linux-arm64.gz")]
      | map({name:.,browser_download_url:("https://fixture.invalid/" + $tag + "/" + .)})}' > "$out"
  [[ -z "$format" ]] || printf 200
}

runtime_hooks_model() {
  if [[ "$APP_FAULT" == none && -s "$c/retry-needed" ]]; then
    : > "$c/requests"
    : > "$c/downloads"
    : > "$c/order"
    : > "$c/retry-needed"
  fi
  curl() { goatcounter_release_http "$@"; }
  curl_download() {
    printf '%s\n' "$2" >> "$c/downloads"
    printf 'download\n' >> "$c/order"
    case "$APP_FAULT" in
      download | decode)
        printf 'retry\n' > "$c/retry-needed"
        [[ "$APP_FAULT" != download ]] || return 22
        printf 'not gzip\n' > "$1"
        ;;
      *) gzip -c "$c/payload/program" > "$1" ;;
    esac
  }
  dpkg() {
    if [[ "$*" == --print-architecture ]]; then cat "$c/architecture"; else command dpkg "$@"; fi
  }
  get_lxc_ip() {
    printf 'lookup\n' >> "$c/ip-lookup"
    LOCAL_IP=10.20.30.40
    if [[ "$APP_FAULT" == ipv6 ]]; then LOCAL_IP=2001:db8::42; fi
  }
  apt() {
    printf '%s\n' "$*" > "$c/packages"
    printf 'goatcounter-package-model\n'
  }
  openssl() {
    [[ "$*" == 'rand -base64 48' ]] || return 65
    [[ "$APP_FAULT" != entropy ]] || return 42
    printf '%s\n' "$fixture_password"
  }
  id() {
    if [[ "$*" == '-u goatcounter' ]]; then
      [[ -s "$c/account" ]] || return 1
      printf '105\n'
    else
      command id "$@"
    fi
  }
  useradd() { printf '%s\n' "$*" > "$c/account"; }
  install() {
    if [[ "$*" == *'-o goatcounter -g goatcounter'* ]]; then
      command install -d -m 0750 -o 105 -g 105 "$c/goatcounter-state" "$c/goatcounter-state/tmp"
    else
      command install "$@"
    fi
  }
  runuser() {
    local state=$c/goatcounter-state
    local domain email
    domain=$(< "$c/domain")
    email=$(< "$c/email")
    printf 'provision\n' >> "$c/order"
    [[ "$*" == "-u goatcounter -- /opt/goatcounter/goatcounter db create site -createdb -db sqlite+$state/db.sqlite3 -vhost $domain -user.email $email" &&
      "${GOATCOUNTER_USER_PASSWORD:-}" == "$fixture_password" && "$TMPDIR" == "$state/tmp" ]] || return 66
    printf '%s\n' "$GOATCOUNTER_USER_PASSWORD"
    printf '%s\n' "$GOATCOUNTER_USER_PASSWORD" >&2
    [[ "$APP_FAULT" != db-error ]] || return 44
    printf 'provisioned %s %s\n' "$domain" "$email" > "$state/db.sqlite3"
  }
  mv() {
    if [[ "$APP_FAULT" == publication && "$#" == 4 && "$3" == /opt/goatcounter/.asset-file.* &&
      "$4" == /opt/goatcounter/goatcounter ]]; then
      printf 'retry\n' > "$c/retry-needed"
      printf 'blocked\n' > "$c/blocked-rename"
      return 54
    fi
    command mv "$@"
  }
  systemctl() {
    printf '%s\n' "$1" >> "$c/order"
    printf '%s\n' "$*" >> "$c/service-attempts"
    if [[ "$APP_FAULT" == restart ]]; then
      printf 'retry\n' > "$c/retry-needed"
      return 53
    fi
    printf '%s\n' "$*" >> "$c/services"
    printf '%s %s\n' "$(/opt/goatcounter/goatcounter)" "$(< "$HOME/.goatcounter")" > "$c/active-release"
  }
  if [[ "$APP_ROLE" == install ]]; then set -x; fi
}

runtime_hooks_setup() {
  local arch=amd64 domain=10.20.30.40 email=admin@goatcounter.localhost
  case "$variant" in *arm64) arch=arm64 ;; esac
  if [[ "$variant" == fresh-domain-arm64 ]]; then
    domain=analytics.example.test email=owner@example.test
    printf 'var_lxc_domain=%s\nvar_lxc_admin_email=%s\n' "$domain" "$email" > "$c/context.sh"
  elif [[ "$variant" == fresh-unsafe-domain ]]; then
    printf 'var_lxc_domain="https://analytics.example.test"\n' > "$c/context.sh"
  fi
  printf '%s\n' "$arch" > "$c/architecture"
  printf '%s\n' "$domain" > "$c/domain"
  printf '%s\n' "$email" > "$c/email"
  touch "$c/"{requests,downloads,order,service-attempts,retry-needed,packages,ip-lookup}
  printf '#!/bin/sh\nprintf "new-goatcounter\\n"\n' > "$c/payload/program"
  [[ "$role" == update ]] || return 0

  local config=$c/etc/goatcounter unit=$c/etc/systemd/system/goatcounter.service
  mkdir -p "$config" "$c/goatcounter-state/custom" "$unit.d"
  printf 'GOATCOUNTER_DB=sqlite+%s/custom/analytics.sqlite3\nGOATCOUNTER_LISTEN=:8080\n' \
    "$c/goatcounter-state" > "$config/goatcounter.env"
  printf 'operator credential\n' > "$config/credentials"
  printf 'existing unit\n' > "$unit"
  printf '[Service]\nRestartSec=2s\n' > "$unit.d/operator.conf"
  printf 'existing site and analytics\n' > "$c/goatcounter-state/custom/analytics.sqlite3"
  chmod 0640 "$config/goatcounter.env"
  chmod 0600 "$config/credentials"
  printf '#!/bin/sh\nprintf "old-goatcounter\\n"\n' > "$c/opt/goatcounter/goatcounter"
  chmod 0755 "$c/opt/goatcounter/goatcounter"
  stat -c '%u:%g:%a:%i' "$c/opt/goatcounter/goatcounter" > "$c/old-code"
  local installed=2.6.0
  case "$variant" in
    no-update | force) installed=2.7.0 ;;
    missing-binary) rm "$c/opt/goatcounter/goatcounter" ;;
    missing-config) mv "$config/goatcounter.env" "$c/absent-config" ;;
    missing-unit) mv "$unit" "$c/absent-unit" ;;
    missing-state) mv "$c/goatcounter-state" "$c/absent-state" ;;
  esac
  printf '%s\n' "$installed" > "$c/home/.goatcounter"
  if [[ "$variant" == force ]]; then printf 'interrupted update\n' > "$c/state/goatcounter"; fi
  goatcounter_saved_state > "$c/saved-state"
}

goatcounter_saved_state() {
  local path
  for path in "$c/etc/goatcounter/"{goatcounter.env,credentials} "$c/etc/systemd/system/goatcounter.service" \
    "$c/etc/systemd/system/goatcounter.service.d/operator.conf" "$c/goatcounter-state/custom/analytics.sqlite3"; do
    if [[ -f "$path" ]]; then
      stat -c '%a %u:%g %i' "$path"
      sha256sum "$path"
    else
      printf 'absent %s\n' "$path"
    fi
  done
}

goatcounter_assert_selection() {
  local arch
  arch=$(< "$c/architecture")
  check "$(grep -c '/releases/latest$' "$c/requests" || true)" 1 'queries latest just once'
  if [[ "$role" == update ]]; then
    check "$(grep -c '/releases/tags/v2.7.0$' "$c/requests" || true)" 1 'deployment requests the exact selected tag'
  fi
  check "$(cat "$c/downloads")" "https://fixture.invalid/v2.7.0/goatcounter-v2.7.0-linux-${arch}.gz" \
    'selects exact gzip asset for the architecture'
}

goatcounter_assert_service() {
  check "$(cat "$c/services")" "$1 goatcounter.service" 'only the GoatCounter service is activated'
  check "$(cat "$c/order")" "$2" 'activation follows the required provisioning or publication'
  check "$(cat "$c/active-release")" 'new-goatcounter 2.7.0' 'activation consumes the published executable and marker'
}

goatcounter_assert_install() {
  local config=$c/etc/goatcounter/goatcounter.env credentials=$c/etc/goatcounter/credentials
  local state=$c/goatcounter-state unit=$c/etc/systemd/system/goatcounter.service property log
  local domain email
  domain=$(< "$c/domain")
  email=$(< "$c/email")
  check "$(cat "$c/packages")" 'install -y openssl' 'installs the entropy dependency'
  if [[ "$mode" == yes ]]; then log=$c/output; else log=$c/build.log; fi
  check "$(grep -Fxc goatcounter-package-model "$log" || true)" 1 'package effects honor the STD mode'
  check "$(cat "$c/account")" "--system --user-group --home-dir $state --shell /usr/sbin/nologin goatcounter" \
    'creates a non-login account'
  check "$(stat -c '%u:%g:%a' "$state" "$state/tmp" "$c/etc/goatcounter" "$config" "$credentials" "$c/opt/goatcounter")" \
    $'105:105:750\n105:105:750\n0:0:750\n0:0:640\n0:0:600\n0:0:755' 'state, config, credentials and code have expected ownership'
  check "$(cat "$state/db.sqlite3")" "provisioned $domain $email" 'native CLI model receives exact arguments and a password in the environment'
  # Keep credential contents out of the check's failure output as well.
  # shellcheck source=/dev/null
  check "$(source "$credentials" && [[ "$DOMAIN" == "$domain" && "$EMAIL" == "$email" &&
    "$PASSWORD" == "$fixture_password" ]] && printf yes)" yes 'root credential file contains the generated login'
  local expected_lookups=1 # The cold install preamble resolves LOCAL_IP once in both cases.
  if [[ "$variant" == fresh ]]; then expected_lookups=2; fi
  check "$(wc -l < "$c/ip-lookup")" "$expected_lookups" 'explicit hostname needs no app-level address discovery'
  for property in "GOATCOUNTER_DB=sqlite+$state/db.sqlite3" GOATCOUNTER_LISTEN=:80 GOATCOUNTER_TLS=http \
    GOATCOUNTER_AUTOMIGRATE=true "TMPDIR=$state/tmp"; do
    check "$(grep -Fx "$property" "$config" || true)" "$property" "server environment sets $property"
  done
  for property in User=goatcounter Group=goatcounter "WorkingDirectory=$state" "EnvironmentFile=$config" \
    'ExecStart=/opt/goatcounter/goatcounter serve' AmbientCapabilities=CAP_NET_BIND_SERVICE \
    CapabilityBoundingSet=CAP_NET_BIND_SERVICE Restart=on-failure RestartSec=5s; do
    check "$(grep -Fx "$property" "$unit" || true)" "$property" "unit sets $property"
  done
  goatcounter_assert_selection
  goatcounter_assert_service 'enable -q --now' $'download\nprovision\nenable'
}

runtime_hooks_assert() {
  if [[ "$role" == install ]]; then
    check "$(grep -Fl "$fixture_password" "$c/output" "$c/build.log" "$c/errors.log" \
      "$c/local/sbin/install-bundle.sh" 2> /dev/null || true)" '' 'password is absent from tracing, logs and baked bundle'
    case "$variant" in
      fresh | fresh-domain-arm64) goatcounter_assert_install ;;
      *)
        check "$(test ! -e "$c/goatcounter-state/db.sqlite3" && test ! -e "$c/etc/goatcounter/credentials" &&
          test ! -e "$c/etc/systemd/system/goatcounter.service" && printf yes)" yes 'failure before provisioning completion leaves no database, credentials or unit'
        case "$variant" in
          fresh-entropy) check "$(cat "$c/order")" download 'entropy failure never invokes native provisioning' ;;
          fresh-db-error) check "$(cat "$c/order")" $'download\nprovision' 'native error never attempts activation' ;;
          *) check "$(cat "$c/order")" '' 'unsafe or IPv6 vhost is refused before release or provisioning effects' ;;
        esac
        ;;
    esac
    return
  fi
  check "$(goatcounter_saved_state)" "$(cat "$c/saved-state")" 'update preserves operator settings, credentials, unit, drop-in and relocated database'
  case "$variant" in
    no-update | checker | missing-*)
      check "$(cat "$c/order")" '' 'no-update or refusal does not download or touch the service'
      if [[ "$variant" == missing-* ]]; then
        check "$(cat "$c/requests")" '' 'missing installation refuses before lookup'
      fi
      ;;
    selected* | force)
      goatcounter_assert_selection
      goatcounter_assert_service restart $'download\nrestart'
      ;;
    download | decode | publication)
      goatcounter_assert_selection
      check "$(cat "$c/order")" download 'failed deployment never touches the service'
      check "$("$c/opt/goatcounter/goatcounter")" old-goatcounter 'failed deployment retains executable bytes'
      check "$(stat -c '%u:%g:%a:%i' "$c/opt/goatcounter/goatcounter")" "$(cat "$c/old-code")" \
        'failed deployment retains the executable inode and mode'
      check "$(cat "$c/home/.goatcounter")" 2.6.0 'failed deployment retains the version marker'
      if [[ "$variant" == publication ]]; then
        check "$(cat "$c/blocked-rename")" blocked 'fault reaches final executable publication'
      fi
      ;;
    restart)
      goatcounter_assert_selection
      check "$(cat "$c/order")" $'download\nrestart' 'restart attempted only after publication'
      check "$(cat "$c/service-attempts")" 'restart goatcounter.service' 'failed restart is attempted once'
      check "$("$c/opt/goatcounter/goatcounter") $(cat "$c/home/.goatcounter")" 'new-goatcounter 2.7.0' 'restart failure retains the published release for pending retry'
      check "$(grep -Fc 'Updated GoatCounter' "$c/output" || true)" 0 'failed restart does not claim success'
      ;;
  esac
}

runtime_hooks_retry_needed() { [[ "$role" == update && -s "$c/retry-needed" ]]; }

runtime_hooks_retry_assert() {
  goatcounter_assert_selection
  goatcounter_assert_service restart $'download\nrestart'
  check "$(goatcounter_saved_state)" "$(cat "$c/saved-state")" 'ordinary pending retry preserves operator state'
}

runtime_hooks_main "$@"
