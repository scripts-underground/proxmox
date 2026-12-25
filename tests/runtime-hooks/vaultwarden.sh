#!/usr/bin/env bash
# Separate server and Web-Vault selections feed compiler, executable and display.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/release-outcomes.sh"
app=vaultwarden
hook_paths=(/tmp/vaultwarden-src tmp/vaultwarden-src)
release_components=(vaultwarden vaultwarden_webvault)
release_repos=(dani-garcia/vaultwarden dani-garcia/bw_web_builds)
release_providers=(gh gh)
release_tags=(v2.0.0 v3.0.0)
release_assets=(source.tar.gz bw_web_fixture.tar.gz)
release_formats=(tarball prebuild)
variants=(selected pinned no-update first-current second-current checker17 checker22 second17 second22 pinned17 pinned22)

runtime_hooks_variant() {
  case "$variant" in
    checker17 | second17 | pinned17) fault=checker17 ;;
    checker22 | second22 | pinned22) fault=checker22 ;;
  esac
}
runtime_hooks_model() {
  release_outcomes_model
  release_tags[0]=$(cat "$c/app-tag")
  var_appversion=$(cat "$c/app-pin")
  # The actual frozen core menu selects its first tag in silent mode.
  PHS_SILENT=1
  cargo() {
    [[ "$*" == 'build --features sqlite,mysql,postgresql --release' ]] || return 65
    printf '%s|%s\n' "$(cat source-tag)" "$VW_VERSION" >> "$c/builds"
    mkdir -p target/release
    {
      printf '#!/usr/bin/env bash\n'
      printf 'vaultwarden_consumer() {\n'
      printf '  if [[ "${1:-}" == --version ]]; then printf "Vaultwarden %%s\\n" %q; else printf "%%s\\n" %q; fi\n' "$VW_VERSION" "$(cat source-tag)|$VW_VERSION"
      printf '}\nvaultwarden_consumer "$@"\n'
    } > target/release/vaultwarden
    chmod 0755 target/release/vaultwarden
  }
  systemctl() {
    printf '%s\n' "$*" >> "$c/services"
    printf 'service %s\n' "$*" >> "$c/events"
    case "$*" in
      'stop vaultwarden') ;;
      'start vaultwarden')
        printf '%s|%s\n' "$(/opt/vaultwarden/bin/vaultwarden)" "$(cat /opt/vaultwarden/web-vault/index.html)" >> "$c/start-consumers"
        ;;
      *) return 65 ;;
    esac
  }
}
runtime_hooks_setup() {
  release_tags[0]=v2.0.0
  case "$variant" in pinned*) release_tags[0]=v1.8.0 ;; esac
  release_outcomes_setup
  printf '%s\n' "${release_tags[0]}" > "$c/app-tag"
  : > "$c/app-pin"
  case "$variant" in pinned*) printf '%s\n' "${release_tags[0]}" > "$c/app-pin" ;; esac
  for log in builds start-consumers; do : > "$c/$log"; done
  mkdir -p "$c/opt/vaultwarden/"{bin,data,web-vault}
  printf '[Service]\nExecStart=/opt/vaultwarden/bin/vaultwarden\n' > "$c/etc/systemd/system/vaultwarden.service"
  printf 'ADMIN_TOKEN=operator\nWEB_VAULT_ENABLED=true\n' > "$c/opt/vaultwarden/.env"
  printf 'operator database\n' > "$c/opt/vaultwarden/data/db.sqlite3"
  printf 'installed web-vault\n' > "$c/opt/vaultwarden/web-vault/index.html"
  printf 'vaultwarden %s\n' "${release_tags[0]}" > "$c/payloads/vaultwarden/source-tag"
  printf 'web-vault v3.0.0\n' > "$c/payloads/vaultwarden_webvault/index.html"
  printf '3.0.0\n' > "$c/payloads/vaultwarden_webvault/version.txt"
  local installed=1.0.0
  case "$variant" in no-update | first-current | second17 | second22) installed=${release_tags[0]#v} ;; esac
  release_outcomes_write_executable "$c/opt/vaultwarden/bin/vaultwarden" "Vaultwarden $installed"
  printf '%s\n' "$installed" > "$c/home/.vaultwarden"
  [[ "$variant" != second-current ]] || printf '3.0.0\n' > "$c/home/.vaultwarden_webvault"
  case "$variant" in second17 | second22) printf 'vaultwarden_webvault\n' > "$c/fault-component" ;; esac
  command cp "$c/opt/vaultwarden/bin/vaultwarden" "$c/executable-before"
  local component
  for component in "${release_components[@]}"; do command cp "$c/home/.$component" "$c/$component-marker-before"; done
}
vaultwarden_state_assert() {
  runtime_hooks_configuration_assert
  check "$(cat "$c/opt/vaultwarden/data/db.sqlite3")" 'operator database' "$app/$mode/$variant server data retained"
}
vaultwarden_component_assert() {
  local server=$1 web=$2 output=$3 tag=${release_tags[0]}
  vaultwarden_state_assert
  if [[ "$server" == yes ]]; then
    check "$(cat "$c/builds")" "vaultwarden $tag|${tag#v}" "$app/$mode/$variant cargo consumes selected source and normalized VW_VERSION"
    check "$("$c/opt/vaultwarden/bin/vaultwarden")" "vaultwarden $tag|${tag#v}" "$app/$mode/$variant published executable carries compiler inputs"
    check "$(grep -cF "Updated VaultWarden to ${tag#v}" "$output" || true)" 1 "$app/$mode/$variant server display agrees with compiled selection"
    check "$(cat "$c/home/.vaultwarden")" "${tag#v}" "$app/$mode/$variant server marker"
    check "$(grep -cxF "https://github.com/dani-garcia/vaultwarden/archive/refs/tags/$tag.tar.gz" "$c/downloads" || true)" 1 "$app/$mode/$variant raw selected source download"
  else
    check "$(cmp -s "$c/executable-before" "$c/opt/vaultwarden/bin/vaultwarden" && printf same || printf changed)" same "$app/$mode/$variant previous executable retained"
    check "$(stat -c %s "$c/builds")" 0 "$app/$mode/$variant no server build"
    check "$(cmp -s "$c/vaultwarden-marker-before" "$c/home/.vaultwarden" && printf same || printf changed)" same "$app/$mode/$variant server marker retained"
  fi
  if [[ "$web" == yes ]]; then
    check "$(cat "$c/opt/vaultwarden/web-vault/index.html")" 'web-vault v3.0.0' "$app/$mode/$variant independent Web-Vault payload"
    check "$(cat "$c/opt/vaultwarden/web-vault/version.txt")" 3.0.0 "$app/$mode/$variant selected Web-Vault version consumer"
    check "$(grep -cF 'Updated Web-Vault to 3.0.0' "$output" || true)" 1 "$app/$mode/$variant Web-Vault display matches payload"
    check "$(cat "$c/home/.vaultwarden_webvault")" 3.0.0 "$app/$mode/$variant independent Web-Vault marker"
    check "$(grep -cxF 'https://fixture.invalid/vaultwarden_webvault/v3.0.0/bw_web_fixture.tar.gz' "$c/downloads" || true)" 1 "$app/$mode/$variant independent selected asset"
  else
    check "$(cat "$c/opt/vaultwarden/web-vault/index.html")" 'installed web-vault' "$app/$mode/$variant previous Web-Vault retained"
    check "$(cmp -s "$c/vaultwarden_webvault-marker-before" "$c/home/.vaultwarden_webvault" && printf same || printf changed)" same "$app/$mode/$variant Web-Vault marker retained"
  fi
  check "$(grep -c 'v9.0.0' "$c/downloads" || true)" 0 "$app/$mode/$variant moving latest not deployed"
}
vaultwarden_selected_assert() {
  local output=$1 tag=${release_tags[0]}
  vaultwarden_component_assert yes yes "$output"
  check "$(tail -n 2 "$c/start-consumers")" "$(printf 'vaultwarden %s|%s|installed web-vault\nvaultwarden %s|%s|web-vault v3.0.0' "$tag" "${tag#v}" "$tag" "${tag#v}")" "$app/$mode/$variant service reads each independently published component"
  check "$(cat "$c/attempt-latest")" "$([[ -s "$c/app-pin" ]] && printf vaultwarden_webvault || printf 'vaultwarden\nvaultwarden_webvault')" "$app/$mode/$variant explicit app pin never becomes dependency pin"
}
runtime_hooks_assert() {
  local server=no web=no
  case "$variant" in selected | pinned | second-current) server=yes ;; esac
  case "$variant" in selected | pinned | first-current) web=yes ;; esac
  vaultwarden_component_assert "$server" "$web" "$c/output"
  if [[ "$server" == yes && "$web" == yes ]]; then vaultwarden_selected_assert "$c/output"; fi
  if [[ "$server" == no && "$web" == no ]]; then
    check "$(stat -c %s "$c/services")" 0 "$app/$mode/$variant no component service work"
    check "$(stat -c %s "$c/downloads")" 0 "$app/$mode/$variant no component deployment"
  fi
  case "$variant" in checker* | pinned17 | pinned22)
    check "$(grep -cF 'bw_web_builds' "$c/requests" || true)" 0 "$app/$mode/$variant server error prevents independent Web-Vault check"
    ;;
  esac
  sha256sum "$c/local/sbin/update" > "$c/updater-before-retry"
}
runtime_hooks_retry_assert() {
  vaultwarden_selected_assert "$c/retry-output"
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/updater-before-retry")" "$app/$mode/$variant identical frozen retry command"
  check "$(grep -c 'redoing it' "$c/retry-output" || true)" 1 "$app/$mode/$variant fresh retry consumes pending"
}
runtime_hooks_main "$@"
