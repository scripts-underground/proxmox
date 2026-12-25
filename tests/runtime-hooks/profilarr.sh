#!/usr/bin/env bash
# Real pinned ZIP publication precedes independent app selection and compilation.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/release-outcomes.sh"
app=profilarr
hook_paths=(/var/lib/profilarr var/lib/profilarr)
release_components=(deno profilarr)
release_repos=(denoland/deno Dictionarry-Hub/profilarr)
release_providers=(gh gh)
release_tags=(v2.7.5 v3.0.0)
release_assets=(deno-fixture.zip source.tar.gz)
release_formats=(zip tarball)
variants=(selected pinned no-update first-current second-current checker17 checker22 checker-one malformed transfer17 transfer22 partial17 partial22 second17 second22)

runtime_hooks_variant() {
  case "$variant" in
    checker17 | second17) fault=checker17 ;;
    checker22 | second22) fault=checker22 ;;
    checker-one | malformed | transfer17 | transfer22 | partial17 | partial22) fault=$variant ;;
  esac
}
runtime_hooks_expected() {
  case "$fault" in
    checker17) expected=17 ;;
    checker22 | checker-one | malformed) expected=22 ;;
    transfer17 | transfer22 | partial17 | partial22) expected=250 ;;
  esac
}

# This is an external compiler model transported as the executable ZIP member,
# never a shell-function replacement for deno or the archive publisher.
profilarr_deno_main() {
  if [[ "${1:-}" == --version ]]; then
    printf 'deno %s (%s)\n' "$fixture_deno_version" "$fixture_deno_origin"
    return
  fi
  local source version consumer
  source=$(cat source-tag)
  version=$(sed -n "s/^[[:space:]]*version: '\([^']*\)',$/\1/p" src/lib/shared/build.ts)
  [[ -n "$version" ]] || return 65
  consumer="$source|$version|deno $fixture_deno_version ($fixture_deno_origin)"
  printf '%s|%s|%s|%s\n' "$*" "$consumer" "${APP_BASE_PATH-unset}" "${VITE_CHANNEL-unset}" >> "$APP_FIXTURE/builds"
  printf 'deno %s\n' "$1" >> "$APP_FIXTURE/events"
  case "$*" in
    'install --node-modules-dir') ;;
    'run -A npm:vite build')
      mkdir -p dist/build/static
      printf '%s\n' "$consumer" > dist/build/server.js
      printf '%s\n' "$consumer" > dist/build/static/index.html
      printf 'controlled compiler input\n' > dist/build/mod.ts
      ;;
    "compile --no-check --allow-net --allow-read --allow-write --allow-env --allow-ffi --allow-run --allow-sys --target $(uname -m)-unknown-linux-gnu --output dist/build/profilarr dist/build/mod.ts")
      [[ -s dist/build/mod.ts ]] || return 65
      printf '#!/usr/bin/env bash\nprintf "%%s\\n" %q\n' "$consumer" > dist/build/profilarr
      chmod 0755 dist/build/profilarr
      ;;
    *) return 65 ;;
  esac
}
profilarr_write_deno() {
  local path=$1 version=$2 origin=$3
  {
    printf '#!/usr/bin/env bash\nset -euo pipefail\n'
    printf 'fixture_deno_version=%q\nfixture_deno_origin=%q\n' "$version" "$origin"
    declare -f profilarr_deno_main
    printf 'profilarr_deno_main "$@"\n'
  } > "$path"
  chmod 0755 "$path"
}

profilarr_curl() {
  local argument url='' deno
  for argument in "$@"; do
    case "$argument" in https:*) url=$argument ;; esac
  done
  if [[ "$url" == https://api.github.com/repos/Dictionarry-Hub/profilarr/releases/* ]]; then
    # Consume the actual published file before the independent app lookup.
    deno=$(/usr/local/bin/deno --version) || return $?
    printf '%s|%s\n' "$deno" "$(cat "$HOME/.deno")" >> "$c/app-check-deno"
    printf 'app-observe %s\n' "$deno" >> "$c/events"
  fi
  release_outcomes_curl "$@"
}
profilarr_download() {
  local destination=$1 url=$2 status
  if [[ "$url" == "https://fixture.invalid/deno/v2.7.5/${release_assets[0]}" ]]; then
    case "$APP_FAULT" in
      transfer17 | transfer22)
        printf '%s\n' "$url" >> "$c/downloads"
        printf 'download %s\n' "$url" >> "$c/events"
        printf '%s bytes=0\n' "$APP_FAULT" >> "$c/faults"
        status=${APP_FAULT#transfer}
        return "$status"
        ;;
      partial17 | partial22)
        release_outcomes_download "$@" || return $?
        truncate -s 32 "$destination" || return $?
        printf '%s bytes=%s\n' "$APP_FAULT" "$(stat -c %s "$destination")" >> "$c/faults"
        status=${APP_FAULT#partial}
        return "$status"
        ;;
    esac
  fi
  release_outcomes_download "$@"
}
runtime_hooks_model() {
  release_outcomes_model
  release_assets[0]=$(cat "$c/deno-asset")
  release_tags[1]=$(cat "$c/app-tag")
  var_appversion=$(cat "$c/app-pin")
  local log
  # Reset observations only. Pending and all deployed bytes survive the retry.
  for log in requests downloads events faults services builds app-check-deno start-consumers; do : > "$c/$log"; done
  curl() { profilarr_curl "$@"; }
  curl_download() { profilarr_download "$@"; }
  systemctl() {
    printf '%s\n' "$*" >> "$c/services"
    printf 'service %s\n' "$*" >> "$c/events"
    case "$*" in
      'stop profilarr') ;;
      'start profilarr')
        /opt/profilarr/app/profilarr > "$c/start-consumers"
        cat /opt/profilarr/app/server.js /opt/profilarr/app/static/index.html >> "$c/start-consumers"
        cat "$c/etc/default/profilarr" > "$c/started-config"
        ;;
      *) return 65 ;;
    esac
  }
}
runtime_hooks_setup() {
  release_tags=(v2.7.5 v3.0.0)
  [[ "$variant" != pinned ]] || release_tags[1]=v1.8.0
  release_assets[0]="deno-$(uname -m)-unknown-linux-gnu.zip"
  release_outcomes_setup
  printf '%s\n' "${release_assets[0]}" > "$c/deno-asset"
  printf '%s\n' "${release_tags[1]}" > "$c/app-tag"
  : > "$c/app-pin"
  [[ "$variant" != pinned ]] || printf '%s\n' "${release_tags[1]}" > "$c/app-pin"
  mkdir -p "$c/payloads/profilarr/src/lib/shared" "$c/opt/profilarr/app/static" "$c/etc/default" "$c/var/lib/profilarr/data"
  printf 'profilarr %s\n' "${release_tags[1]}" > "$c/payloads/profilarr/source-tag"
  printf 'installed source\n' > "$c/opt/profilarr/source-tag"
  printf 'installed server\n' > "$c/opt/profilarr/app/server.js"
  printf 'installed static\n' > "$c/opt/profilarr/app/static/index.html"
  release_outcomes_write_executable "$c/opt/profilarr/app/profilarr" 'installed profilarr'
  printf 'PORT=6868\nHOST=0.0.0.0\nAPP_BASE_PATH=/var/lib/profilarr\n' > "$c/etc/default/profilarr"
  printf 'operator database\n' > "$c/var/lib/profilarr/data/profilarr.db"
  printf '[Service]\nEnvironmentFile=/etc/default/profilarr\nExecStart=/opt/profilarr/app/profilarr\n' > "$c/etc/systemd/system/profilarr.service"
  local deno_version=2.6.0 component
  case "$variant" in no-update | first-current) deno_version=2.7.5 ;; esac
  printf '%s\n' "$deno_version" > "$c/home/.deno"
  [[ "$variant" != second-current ]] || printf '%s\n' "${release_tags[1]#v}" > "$c/home/.profilarr"
  case "$variant" in second17 | second22) printf 'profilarr\n' > "$c/fault-component" ;; esac
  profilarr_write_deno "$c/local/bin/deno" "$deno_version" installed
  profilarr_write_deno "$c/payloads/deno/deno" 2.7.5 archive
  command cp -p "$c/local/bin/deno" "$c/deno-before"
  command cp -p "$c/opt/profilarr/app/profilarr" "$c/app-before"
  command cp -p "$c/etc/default/profilarr" "$c/config-before"
  command cp -p "$c/etc/systemd/system/profilarr.service" "$c/unit-before"
  for component in "${release_components[@]}"; do command cp "$c/home/.$component" "$c/$component-marker-before"; done
}

profilarr_components_assert() {
  local deno_published=$1 app_published=$2 app_checked=$3
  local deno_version=2.7.5 origin=archive tag=${release_tags[1]} consumer url
  url="https://fixture.invalid/deno/v2.7.5/${release_assets[0]}"
  check "$(cmp -s "$c/config-before" "$c/etc/default/profilarr" && printf same || printf changed)" same "$app/$mode/$variant operator config retained"
  check "$(cmp -s "$c/unit-before" "$c/etc/systemd/system/profilarr.service" && printf same || printf changed)" same "$app/$mode/$variant service unit retained"
  check "$(cat "$c/var/lib/profilarr/data/profilarr.db")" 'operator database' "$app/$mode/$variant data retained"
  if [[ "$deno_published" == yes ]]; then
    check "$(cmp -s "$c/payloads/deno/deno" "$c/local/bin/deno" && printf same || printf changed)" same "$app/$mode/$variant actual ZIP member published"
    check "$(cat "$c/home/.deno")" 2.7.5 "$app/$mode/$variant pinned Deno marker"
    check "$(grep -cxF "$url" "$c/downloads" || true)" 1 "$app/$mode/$variant exact pinned architecture ZIP"
  else
    origin=installed
    deno_version=$(cat "$c/deno-marker-before")
    check "$(cmp -s "$c/deno-before" "$c/local/bin/deno" && printf same || printf changed)" same "$app/$mode/$variant previous Deno executable retained"
    check "$(cmp -s "$c/deno-marker-before" "$c/home/.deno" && printf same || printf changed)" same "$app/$mode/$variant Deno marker retained"
  fi
  check "$(stat -c %a "$c/local/bin/deno")" 755 "$app/$mode/$variant Deno executable mode"
  check "$("$c/local/bin/deno" --version)" "deno $deno_version ($origin)" "$app/$mode/$variant runnable Deno consumer"
  check "$(grep -F '/denoland/deno/releases/' "$c/requests" | grep -vcxF 'https://api.github.com/repos/denoland/deno/releases/tags/v2.7.5' || true)" 0 "$app/$mode/$variant Deno pin never replaced by latest or app selection"
  if [[ "$app_checked" == yes ]]; then
    check "$(sort -u "$c/app-check-deno")" "deno $deno_version ($origin)|$deno_version" "$app/$mode/$variant app lookup consumes completed Deno executable and marker"
  else
    check "$(stat -c %s "$c/app-check-deno")" 0 "$app/$mode/$variant Deno error prevents app lookup consumer"
    check "$(grep -cF 'Dictionarry-Hub/profilarr' "$c/requests" || true)" 0 "$app/$mode/$variant no independent app request after Deno failure"
  fi
  if [[ "$app_published" == yes ]]; then
    consumer="profilarr $tag|${tag#v}|deno $deno_version ($origin)"
    check "$(cat "$c/builds")" "$(printf '%s|%s|unset|unset\n%s|%s|/opt/profilarr/dist/build|stable\n%s|%s|/opt/profilarr/dist/build|stable' \
      'install --node-modules-dir' "$consumer" 'run -A npm:vite build' "$consumer" \
      "compile --no-check --allow-net --allow-read --allow-write --allow-env --allow-ffi --allow-run --allow-sys --target $(uname -m)-unknown-linux-gnu --output dist/build/profilarr dist/build/mod.ts" "$consumer")" "$app/$mode/$variant selected source/version reach all three real Deno invocations"
    check "$("$c/opt/profilarr/app/profilarr")" "$consumer" "$app/$mode/$variant installed app executable carries build inputs"
    check "$(cat "$c/start-consumers")" "$(printf '%s\n%s\n%s' "$consumer" "$consumer" "$consumer")" "$app/$mode/$variant service consumes compiled app/server/static outputs"
    check "$(cmp -s "$c/config-before" "$c/started-config" && printf same || printf changed)" same "$app/$mode/$variant service consumes existing config"
    check "$(cat "$c/home/.profilarr")" "${tag#v}" "$app/$mode/$variant independent app marker"
    check "$(grep -cxF "https://github.com/Dictionarry-Hub/profilarr/archive/refs/tags/$tag.tar.gz" "$c/downloads" || true)" 1 "$app/$mode/$variant selected app source downloaded once"
    check "$(grep -E '^(service |deno )' "$c/events")" "$(printf 'service stop profilarr\ndeno install\ndeno run\ndeno compile\nservice start profilarr')" "$app/$mode/$variant stop/build/start order"
  else
    check "$(cmp -s "$c/app-before" "$c/opt/profilarr/app/profilarr" && printf same || printf changed)" same "$app/$mode/$variant previous app executable retained"
    check "$(cat "$c/opt/profilarr/source-tag")" 'installed source' "$app/$mode/$variant previous source retained"
    check "$(cat "$c/opt/profilarr/app/server.js")" 'installed server' "$app/$mode/$variant previous server retained"
    check "$(cat "$c/opt/profilarr/app/static/index.html")" 'installed static' "$app/$mode/$variant previous static retained"
    check "$(cmp -s "$c/profilarr-marker-before" "$c/home/.profilarr" && printf same || printf changed)" same "$app/$mode/$variant app marker retained"
    check "$(stat -c %s "$c/builds")" 0 "$app/$mode/$variant no app build"
    check "$(stat -c %s "$c/services")" 0 "$app/$mode/$variant no service effects"
    check "$(grep -cF 'https://github.com/Dictionarry-Hub/profilarr/archive/' "$c/downloads" || true)" 0 "$app/$mode/$variant no app deployment"
  fi
  check "$(grep -c 'v9.0.0' "$c/downloads" || true)" 0 "$app/$mode/$variant moving latest never deployed"
}
profilarr_selected_assert() {
  profilarr_components_assert yes yes yes
  check "$(cat "$c/attempt-latest")" "$([[ -s "$c/app-pin" ]] || printf profilarr)" "$app/$mode/$variant only unpinned app resolves latest once"
  check "$(awk '/^app-observe / {print seen ? "ordered" : "early"; exit} /^download https:\/\/fixture.invalid\/deno\// {seen=1}' "$c/events")" ordered "$app/$mode/$variant runnable pinned archive precedes independent app lookup"
}
runtime_hooks_assert() {
  local deno=no application=no checked=yes
  case "$variant" in selected | pinned | second-current | second17 | second22) deno=yes ;; esac
  case "$variant" in selected | pinned | first-current) application=yes ;; esac
  case "$variant" in checker* | malformed | transfer* | partial*) checked=no ;; esac
  case "$variant" in
    selected | pinned) profilarr_selected_assert ;;
    *) profilarr_components_assert "$deno" "$application" "$checked" ;;
  esac
  case "$variant" in
    no-update | first-current)
      check "$(grep -cF 'https://fixture.invalid/deno/' "$c/downloads" || true)" 0 "$app/$mode/$variant genuine Deno no-op permits app check without publishing Deno"
      check "$(grep -cF 'No update available: deno' "$c/output" || true)" 1 "$app/$mode/$variant actual checker no-update result"
      ;;
    checker* | malformed)
      check "$(stat -c %s "$c/downloads")" 0 "$app/$mode/$variant checker error prevents every deployment"
      ;;
    transfer*) check "$(cat "$c/faults")" "$variant bytes=0" "$app/$mode/$variant failed ZIP transfer reached real deployer" ;;
    partial*) check "$(cat "$c/faults")" "$variant bytes=32" "$app/$mode/$variant partial ZIP transfer reached real deployer" ;;
  esac
  if [[ "$expected" != 0 ]]; then
    check "$(cat "$c/state/$pending_key")" normal "$app/$mode/$variant terminal failure retains pending"
    check "$(grep -cE 'No update available|Updated successfully!' "$c/output" || true)" 0 "$app/$mode/$variant failure is never a successful no-op"
  fi
  sha256sum "$c/local/sbin/update" > "$c/updater-before-retry"
}
runtime_hooks_retry_assert() {
  profilarr_selected_assert
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/updater-before-retry")" "$app/$mode/$variant identical frozen updater on retry"
  check "$(grep -c 'redoing it' "$c/retry-output" || true)" 1 "$app/$mode/$variant fresh process consumes retained pending"
}
runtime_hooks_main "$@"
