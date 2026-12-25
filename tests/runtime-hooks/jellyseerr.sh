#!/usr/bin/env bash
# Cold migration consent/emission and frozen pending retry. Standalone execution
# and each emission writer fault are additionally covered by installer-transport.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/harness.sh"
app=jellyseerr script_type=lxc
hook_paths=(/opt/jellyseerr app /usr/bin/update updater-bin/update /usr/bin/.update.XXXXXXXX updater-bin/.update.XXXXXXXX)
variants=(accept decline definition chmod publication)
runtime_hooks_variant() { fault=$variant; }
runtime_hooks_model() {
  export INSTALL_LOG="$BUILD_LOG"
  : > "$INSTALL_LOG"
  msg_info() { :; }
  msg_ok() { printf 'ok %s\n' "$*"; }
  msg_warn() { printf 'warn %s\n' "$*"; }
  msg_error() { printf 'error %s\n' "$*"; }
  curl() {
    printf 'unexpected HTTP\n' >> "$c/http"
    return 91
  }
  function declare {
    if [[ "$APP_FAULT" == definition && "$*" == '-f run_downloaded_script _tools_stage_dir' ]]; then
      builtin printf '# partial definition\n'
      return 62
    fi
    builtin declare "$@"
  }
  chmod() {
    if [[ "$APP_FAULT" == chmod && "$*" == "0755 $c/updater-bin/.update."* ]]; then return 63; fi
    command chmod "$@"
  }
  mv() {
    if [[ "$APP_FAULT" == publication && "${!#}" == "$c/updater-bin/update" ]]; then return 64; fi
    command mv "$@"
  }
}
runtime_hooks_setup() {
  mkdir -p "$c/app" "$c/updater-bin"
  printf '{"version":"2.7.3"}\n' > "$c/app/package.json"
  printf 'old updater\n' > "$c/updater-bin/update"
  chmod 0751 "$c/updater-bin/update"
  printf 'foreign stage\n' > "$c/updater-bin/.update.foreign"
  if [[ "$variant" == decline ]]; then printf 'n\n'; else printf 'y\n'; fi > "$c/stdin"
}
runtime_hooks_expected() {
  case "$fault" in definition) expected=62 ;; chmod) expected=63 ;; publication) expected=64 ;; esac
}
runtime_hooks_publication_assert() {
  check "$(head -n 1 "$c/updater-bin/update")" '#!/usr/bin/env bash' "$app/$variant Bash updater published"
  check "$(stat -c %a "$c/updater-bin/update")" 755 "$app/$variant mode precedes publication"
  check "$(grep -c '^run_downloaded_script ' "$c/updater-bin/update")" 2 "$app/$variant helper plus terminal invocation"
  check "$(test -e "$c/http" && printf requested || printf absent)" absent "$app/$variant no migration HTTP during emission"
}
runtime_hooks_assert() {
  if [[ "$expected" == 0 && "$variant" != decline ]]; then
    runtime_hooks_publication_assert
    check "$(grep -c "Please type 'update' again" "$c/output" || true)" 1 "$app/$variant migration remains next invocation"
  else
    check "$(cat "$c/updater-bin/update")" 'old updater' "$app/$variant prior updater bytes retained"
    check "$(stat -c %a "$c/updater-bin/update")" 751 "$app/$variant prior mode retained"
    check "$(grep -c '^ok Switched update script' "$c/output" || true)" 0 "$app/$variant no false publication success"
  fi
  check "$(find "$c/updater-bin" -maxdepth 1 -name '.update.*' | wc -l)" 1 "$app/$variant only owned publication stage removed"
  check "$(cat "$c/updater-bin/.update.foreign")" 'foreign stage' "$app/$variant foreign stage retained"
  check "$(test -e "$c/http" && printf requested || printf absent)" absent "$app/$variant emission never runs migration"
  sha256sum "$c/local/sbin/update" > "$c/frozen-before"
}
runtime_hooks_retry_assert() {
  runtime_hooks_publication_assert
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/frozen-before")" "$app/$variant unchanged frozen retry publisher"
}
runtime_hooks_main "$@"
