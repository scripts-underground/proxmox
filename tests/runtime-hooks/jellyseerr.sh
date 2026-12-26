#!/usr/bin/env bash
# Cold migration consent/emission and frozen pending retry. The migration replaces
# the very command that is running it. Standalone execution of the new command and
# each emission writer fault are additionally covered by installer-transport.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/harness.sh"
app=jellyseerr script_type=lxc
# /usr/local is the fixture's own mount; only the /usr/bin link needs a path of its own.
hook_paths=(/opt/jellyseerr app /usr/bin/update usr-bin/update)
variants=(accept plain-file-alias decline definition chmod publication)
runtime_hooks_variant() { fault=$variant; }
runtime_hooks_model() {
  export INSTALL_LOG="$BUILD_LOG"
  : > "$INSTALL_LOG"
  [[ -f "$c/updater-before" ]] || command cp -p /usr/local/sbin/update "$c/updater-before"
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
    if [[ "$APP_FAULT" == chmod && "$*" == '0755 /usr/local/sbin/.update.'* ]]; then return 63; fi
    command chmod "$@"
  }
  mv() {
    if [[ "$APP_FAULT" == publication && "${!#}" == /usr/local/sbin/update ]]; then return 64; fi
    command mv "$@"
  }
}
runtime_hooks_setup() {
  mkdir -p "$c/app" "$c/usr-bin" "$c/local/sbin"
  printf '{"version":"2.7.3"}\n' > "$c/app/package.json"
  if [[ "$variant" == plain-file-alias ]]; then
    printf 'old updater\n' > "$c/usr-bin/update"
  else
    ln -s /usr/local/sbin/update "$c/usr-bin/update"
  fi
  printf 'foreign stage\n' > "$c/local/sbin/.update.foreign"
  if [[ "$variant" == decline ]]; then printf 'n\n'; else printf 'y\n'; fi > "$c/stdin"
}
runtime_hooks_expected() {
  case "$fault" in definition) expected=62 ;; chmod) expected=63 ;; publication) expected=64 ;; esac
}
runtime_hooks_publication_assert() {
  local resolved
  resolved=$(PATH="$c/local/sbin:$c/usr-bin" type -P update) || resolved=missing
  check "$resolved" "$c/local/sbin/update" "$app/$variant 'update' resolves to the first PATH entry"
  check "$(head -n 1 "$resolved")" '#!/usr/bin/env bash' "$app/$variant Bash updater published"
  check "$(grep -c 'community-scripts/ProxmoxVE/main/ct/seerr.sh' "$resolved")" 1 "$app/$variant 'update' now runs the Seerr script"
  check "$(grep -E '^declare -- (NSAPP|LXC_SCRIPT_ID)=' "$resolved" || true)" $'declare -- NSAPP=seerr\ndeclare -- LXC_SCRIPT_ID=seerr' "$app/$variant identifies itself as Seerr alone"
  check "$(stat -c %a "$resolved")" 755 "$app/$variant mode precedes publication"
  check "$(grep -c '^run_downloaded_script ' "$resolved")" 2 "$app/$variant helper plus terminal invocation"
  check "$(readlink "$c/usr-bin/update" || true)" /usr/local/sbin/update "$app/$variant /usr/bin/update links to the same command"
  check "$(test -e "$c/http" && printf requested || printf absent)" absent "$app/$variant no migration HTTP during emission"
}
runtime_hooks_assert() {
  if [[ "$expected" == 0 && "$variant" != decline ]]; then
    runtime_hooks_publication_assert
    check "$(grep -c "Please type 'update' again" "$c/output" || true)" 1 "$app/$variant migration remains next invocation"
  else
    check "$(cmp -s "$c/updater-before" "$c/local/sbin/update" && printf same || printf changed)" same "$app/$variant prior updater bytes retained"
    check "$(stat -c %a "$c/local/sbin/update")" "$(stat -c %a "$c/updater-before")" "$app/$variant prior mode retained"
    check "$(grep -c '^ok Switched update script' "$c/output" || true)" 0 "$app/$variant no false publication success"
  fi
  check "$(find "$c/local/sbin" -maxdepth 1 -name '.update.*' | wc -l)" 1 "$app/$variant only owned publication stage removed"
  check "$(cat "$c/local/sbin/.update.foreign")" 'foreign stage' "$app/$variant foreign stage retained"
  check "$(test -e "$c/http" && printf requested || printf absent)" absent "$app/$variant emission never runs migration"
}
# The retry ran the retained updater, which then replaced itself.
runtime_hooks_retry_assert() { runtime_hooks_publication_assert; }
runtime_hooks_main "$@"
