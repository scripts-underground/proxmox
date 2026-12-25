#!/usr/bin/env bash
# The declared repository override must reach both real checking and deployment.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/release-outcomes.sh"
app=dawarich
release_components=(dawarich)
release_repos=(operator/dawarich-fork)
release_providers=(gh)
release_tags=(v2.0.0)
release_assets=(source.tar.gz)
release_formats=(tarball)

runtime_hooks_model() {
  release_outcomes_model
  setup_ruby() { printf 'ruby %s rails=%s home=%s\n' "$RUBY_VERSION" "$RUBY_INSTALL_RAILS" "$HOME" >> "$c/preparation"; }
  bundle() {
    printf 'bundle %s|%s\n' "$*" "$(cat /opt/dawarich/app/source-tag)" >> "$c/builds"
    if [[ "$*" == 'exec rake assets:precompile' ]]; then
      mkdir -p public
      cat source-tag > public/compiled-source
    fi
    return 0
  }
  systemctl() {
    printf '%s\n' "$*" >> "$c/services"
    printf 'service %s\n' "$*" >> "$c/events"
    case "$*" in
      'stop dawarich-web dawarich-worker') ;;
      'start dawarich-web dawarich-worker')
        cat /opt/dawarich/app/source-tag /opt/dawarich/app/public/compiled-source > "$c/started-consumer"
        ;;
      *) return 65 ;;
    esac
  }
}
runtime_hooks_setup() {
  release_outcomes_setup
  printf 'var_lxc_git_repo=%q\n' "${release_repos[0]}" > "$c/context.sh"
  for log in preparation builds; do : > "$c/$log"; done
  mkdir -p "$c/root/.rbenv/bin" "$c/opt/dawarich/app/"{config,storage,public} "$c/payloads/dawarich/"{config,storage}
  printf ':\n' > "$c/root/.profile"
  cat > "$c/root/.rbenv/bin/rbenv" << 'SH'
#!/usr/bin/env bash
set -euo pipefail
rbenv_environment() {
  [[ "$*" == 'init - bash' ]] || return 65
  printf ':\n'
}
rbenv_environment "$@"
SH
  chmod 0755 "$c/root/.rbenv/bin/rbenv"
  printf 'installed dawarich\n' > "$c/opt/dawarich/app/source-tag"
  printf 'installed assets\n' > "$c/opt/dawarich/app/public/compiled-source"
  printf 'operator/dawarich-fork v2.0.0\n' > "$c/payloads/dawarich/source-tag"
  printf '3.4.6\n' > "$c/payloads/dawarich/.ruby-version"
  printf 'OTP_ENCRYPTION_PRIMARY_KEY=primary\nOTP_ENCRYPTION_DETERMINISTIC_KEY=deterministic\nOTP_ENCRYPTION_KEY_DERIVATION_SALT=salt\nOPERATOR=retained\n' > "$c/opt/dawarich/.env"
  printf 'operator master key\n' > "$c/opt/dawarich/app/config/master.key"
  printf 'operator encrypted credentials\n' > "$c/opt/dawarich/app/config/credentials.yml.enc"
  printf 'operator storage\n' > "$c/opt/dawarich/app/storage/locations"
  printf 'incoming master key\n' > "$c/payloads/dawarich/config/master.key"
  printf 'incoming credentials\n' > "$c/payloads/dawarich/config/credentials.yml.enc"
  printf 'incoming storage\n' > "$c/payloads/dawarich/storage/locations"
  command cp "$c/home/.dawarich" "$c/marker-before"
}
dawarich_state_assert() {
  local log
  runtime_hooks_configuration_assert
  check "$(cat "$c/opt/dawarich/app/config/master.key")" 'operator master key' "$app/$mode/$variant master key retained"
  check "$(cat "$c/opt/dawarich/app/config/credentials.yml.enc")" 'operator encrypted credentials' "$app/$mode/$variant encrypted credentials retained"
  check "$(cat "$c/opt/dawarich/app/storage/locations")" 'operator storage' "$app/$mode/$variant storage retained through real backup/restore"
  for log in requests downloads; do
    check "$(grep -ciF 'Freika/dawarich' "$c/$log" || true)" 0 "$app/$mode/$variant $log never use default repository"
  done
}
dawarich_selected_assert() {
  dawarich_state_assert
  check "$(cat "$c/opt/dawarich/app/source-tag")" 'operator/dawarich-fork v2.0.0' "$app/$mode/$variant override supplies selected source"
  check "$(cat "$c/started-consumer")" "$(printf 'operator/dawarich-fork v2.0.0\noperator/dawarich-fork v2.0.0')" "$app/$mode/$variant service reads selected source and built assets"
  check "$(cat "$c/home/.dawarich")" 2.0.0 "$app/$mode/$variant matching selected marker"
  check "$(cat "$c/downloads")" 'https://github.com/operator/dawarich-fork/archive/refs/tags/v2.0.0.tar.gz' "$app/$mode/$variant override and raw tag reach archive owner"
  check "$(grep -cxF 'https://api.github.com/repos/operator/dawarich-fork/releases/tags/v2.0.0' "$c/requests" || true)" 1 "$app/$mode/$variant deployer reuses checked repository and tag"
  check "$(cat "$c/attempt-latest")" dawarich "$app/$mode/$variant moving latest cannot change source"
  check "$(cat "$c/preparation")" "ruby 3.4.6 rails=false home=$c/root" "$app/$mode/$variant selected source determines Ruby preparation"
  check "$(tail -n 3 "$c/builds")" "$(printf 'bundle exec rails db:migrate|operator/dawarich-fork v2.0.0\nbundle exec rake assets:precompile|operator/dawarich-fork v2.0.0\nbundle exec rake data:migrate|operator/dawarich-fork v2.0.0')" "$app/$mode/$variant migration/build consumes selected fork"
  check "$(cat "$c/services")" "$(printf 'stop dawarich-web dawarich-worker\nstart dawarich-web dawarich-worker')" "$app/$mode/$variant service order retained"
}
runtime_hooks_assert() {
  dawarich_state_assert
  if [[ "$expected" == 0 && "$variant" != no-update ]]; then
    dawarich_selected_assert
  else
    check "$(cat "$c/opt/dawarich/app/source-tag")" 'installed dawarich' "$app/$mode/$variant runtime unchanged"
    check "$(cat "$c/opt/dawarich/app/public/compiled-source")" 'installed assets' "$app/$mode/$variant assets unchanged"
    check "$(cmp -s "$c/marker-before" "$c/home/.dawarich" && printf same || printf changed)" same "$app/$mode/$variant marker unchanged"
    local log
    for log in downloads services builds preparation; do check "$(stat -c %s "$c/$log")" 0 "$app/$mode/$variant no $log effects"; done
    if [[ "$expected" != 0 ]]; then check "$(cat "$c/state/$pending_key")" normal "$app/$mode/$variant error retains pending"; fi
  fi
  sha256sum "$c/local/sbin/update" > "$c/updater-before-retry"
}
runtime_hooks_retry_assert() {
  dawarich_selected_assert
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/updater-before-retry")" "$app/$mode/$variant retry retains baked repository override"
  check "$(grep -c 'redoing it' "$c/retry-output" || true)" 1 "$app/$mode/$variant fresh retry consumes pending"
}
runtime_hooks_main "$@"
