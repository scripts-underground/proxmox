#!/usr/bin/env bash
# Controlled provider HTTP and service effects for discovered cold app members.
# Selection, deployment, backups, runner and pending remain the production owners.
# Each member supplies parallel component/repo/provider/tag/asset/format arrays.
# shellcheck disable=SC2034,SC2154
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
script_type=lxc
hook_paths=()
variants=(selected no-update checker17 checker22 checker-one malformed)

runtime_hooks_variant() {
  case "$variant" in checker17 | checker22 | checker-one | malformed | extract-one) fault=$variant ;; esac
}

release_outcomes_write_executable() {
  local path=$1 value=$2
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" %q\n' "$value" > "$path"
  chmod 0755 "$path"
}

release_outcomes_zip() {
  python3 - "$1" "$2" << 'PY'
from pathlib import Path
import sys
from zipfile import ZipFile, ZIP_DEFLATED


def write_archive(destination, source):
    root = Path(source)
    with ZipFile(destination, 'w', compression=ZIP_DEFLATED) as archive:
        for path in sorted(root.rglob('*')):
            archive.write(path, path.relative_to(root).as_posix())


if __name__ == '__main__':
    write_archive(*sys.argv[1:])
PY
}

release_outcomes_download() {
  local destination=$1 url=$2 index component tag
  printf '%s\n' "$url" >> "$c/downloads"
  printf 'download %s\n' "$url" >> "$c/events"
  for index in "${!release_components[@]}"; do
    component=${release_components[index]} tag=${release_tags[index]}
    if [[ "$url" == "https://fixture.invalid/$component/$tag/${release_assets[index]}" ||
      "$url" == "https://github.com/${release_repos[index]}/archive/refs/tags/$tag.tar.gz" ||
      "$url" == "https://gitlab.com/${release_repos[index]}/-/archive/$tag/"*.tar.gz ]]; then
      case "${release_formats[index]}" in
        singlefile) command cp "$c/payloads/$component/consumer" "$destination" ;;
        tarball) tar -czf "$destination" -C "$c/payloads" "$component" ;;
        prebuild) tar -czf "$destination" -C "$c/payloads/$component" . ;;
        zip) release_outcomes_zip "$destination" "$c/payloads/$component" ;;
        *) return 65 ;;
      esac
      return
    fi
  done
  printf 'Unexpected archive URL: %s\n' "$url" >&2
  return 65
}

release_outcomes_curl() {
  local out='' format='' url='' index component repo provider tag body endpoint selected='' asset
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
  if [[ "$url" == https://fixture.invalid/* || "$url" == https://github.com/*/archive/refs/tags/* || "$url" == https://gitlab.com/*/-/archive/* ]]; then
    release_outcomes_download "$out" "$url"
    return
  fi
  printf '%s\n' "$url" >> "$c/requests"
  for index in "${!release_components[@]}"; do
    component=${release_components[index]} repo=${release_repos[index]} provider=${release_providers[index]}
    case "$provider" in
      gh) endpoint="https://api.github.com/repos/$repo/releases" ;;
      gh-tag)
        case "$url" in
          "https://api.github.com/repos/$repo/tags?"*) endpoint="https://api.github.com/repos/$repo/tags" ;;
          "https://api.github.com/repos/$repo/git/matching-refs/tags/"*) endpoint="https://api.github.com/repos/$repo/git/matching-refs/tags" ;;
          *) continue ;;
        esac
        ;;
      codeberg) endpoint="https://codeberg.org/api/v1/repos/$repo/releases" ;;
      gl) endpoint="https://gitlab.com/api/v4/projects/${repo//\//%2F}/releases" ;;
      *) return 65 ;;
    esac
    [[ "$url" == "$endpoint" || "$url" == "$endpoint/"* || "$url" == "$endpoint?"* ]] || continue
    printf 'request %s\n' "$component" >> "$c/events"
    tag=${release_tags[index]}
    if [[ "$provider" == gh-tag || "$url" == "$endpoint/latest" || "$url" == "$endpoint" || "$url" == "$endpoint?"* ]]; then
      printf '%s\n' "$component" >> "$c/attempt-latest"
      [[ $(grep -cxF "$component" "$c/attempt-latest") == 1 ]] || tag=v9.0.0
      selected=list
    else
      tag=${url##*/}
      selected=tag
    fi
    asset=${release_assets[index]}
    if [[ "$provider" == gh-tag ]]; then
      if [[ "$url" == *'/git/matching-refs/tags/'* ]]; then
        body=$(command jq -cn --arg tag "$tag" '[{ref:("refs/tags/"+$tag+"-rc1")},{ref:("refs/tags/"+$tag)}]') || return $?
      else
        body=$(command jq -cn --arg tag "$tag" '[{name:($tag+"-rc1")},{name:$tag}]') || return $?
      fi
    elif [[ "$provider" == gl ]]; then
      body=$(command jq -cn --arg tag "$tag" --arg url "https://fixture.invalid/$component/$tag/$asset" '{tag_name:$tag,assets:{links:[{url:$url}]}}') || return $?
    else
      body=$(command jq -cn --arg tag "$tag" --arg asset "$asset" --arg url "https://fixture.invalid/$component/$tag/$asset" '{tag_name:$tag,draft:false,prerelease:false,assets:[{name:$asset,browser_download_url:$url}]}') || return $?
    fi
    if [[ "$component" == "$(< "$c/fault-component")" ]]; then
      case "$APP_FAULT" in
        checker17 | checker22 | checker-one)
          # Plausible response bytes still cannot certify a failed transfer.
          printf '%s\n' "$body" > "$out"
          [[ -z "$format" ]] || printf 200
          case "$APP_FAULT" in checker17) return 17 ;; checker22) return 22 ;; checker-one) return 1 ;; esac
          ;;
        malformed) body='{"tag_name":null}' ;;
      esac
    fi
    if [[ "$selected" == list && "$provider" != gh && "$provider" != gh-tag ]]; then body="[$body]"; fi
    if [[ -n "$out" ]]; then printf '%s\n' "$body" > "$out"; else printf '%s\n' "$body"; fi
    [[ -z "$format" ]] || printf 200
    return 0
  done
  printf 'Unexpected metadata URL: %s\n' "$url" >&2
  return 65
}

release_outcomes_model() {
  : > "$c/attempt-latest"
  curl() { release_outcomes_curl "$@"; }
  curl_download() { release_outcomes_download "$@"; }
  ensure_dependencies() {
    if [[ "${FUNCNAME[1]:-}" == check_for_codeberg_release && "$APP_FAULT" == checker17 ]]; then
      printf 'dependency17\n' >> "$c/faults"
      return 17
    fi
    return 0
  }
  jq() {
    if [[ "${FUNCNAME[1]:-}" == check_for_codeberg_release && "$APP_FAULT" == extract-one ]]; then
      printf 'extraction1\n' >> "$c/faults"
      return 1
    fi
    command jq "$@"
  }
  systemctl() {
    printf '%s\n' "$*" >> "$c/services"
    printf 'service %s\n' "$*" >> "$c/events"
    case "$1" in
      start) "$release_executable" > "$c/started-consumer" ;;
      stop) ;;
      *) return 65 ;;
    esac
  }
}
runtime_hooks_model() { release_outcomes_model; }

release_outcomes_setup() {
  local index component
  for log in requests downloads events faults; do : > "$c/$log"; done
  printf '%s\n' "${release_components[0]}" > "$c/fault-component"
  for index in "${!release_components[@]}"; do
    component=${release_components[index]}
    mkdir -p "$c/payloads/$component" "$c/opt/$component"
    printf '1.0.0\n' > "$c/home/.$component"
    if [[ "$variant" == no-update ]]; then
      if [[ "${release_providers[index]}" == gh-tag ]]; then
        printf '%s\n' "${release_tags[index]}" > "$c/home/.$component"
      else
        printf '%s\n' "${release_tags[index]#v}" > "$c/home/.$component"
      fi
    fi
  done
}

release_outcomes_snapshot() {
  command cp -p "$c$release_executable" "$c/executable-before"
  command cp -p "$c/home/.$app" "$c/marker-before"
}

runtime_hooks_expected() {
  case "$fault" in
    checker17) expected=17 ;;
    checker22 | checker-one | extract-one) expected=22 ;;
    malformed)
      expected=22
      [[ "${release_providers[0]}" != codeberg ]] || expected=250
      ;;
  esac
}

release_outcomes_selected_assert() {
  check "$("$c$release_executable")" "selected ${release_tags[0]}" "$app/$mode/$variant selected executable consumer"
  check "$(cat "$c/started-consumer")" "selected ${release_tags[0]}" "$app/$mode/$variant service sees selected bytes"
  check "$(cat "$c/home/.$app")" "${release_tags[0]#v}" "$app/$mode/$variant selected marker"
  check "$(grep -c 'v9.0.0' "$c/downloads" || true)" 0 "$app/$mode/$variant moving latest never reaches consumer"
  check "$(tail -n 2 "$c/services")" "$(printf 'stop %s\nstart %s' "$app" "$app")" "$app/$mode/$variant stop/deploy/start order"
}

release_outcomes_assert() {
  release_outcomes_state_assert
  if [[ "$expected" == 0 && "$variant" != no-update ]]; then
    release_outcomes_selected_assert
    check "$(wc -l < "$c/downloads")" 1 "$app/$mode/$variant one selected deployment"
    check "$(wc -l < "$c/attempt-latest")" 1 "$app/$mode/$variant checker alone resolves latest"
    check "$(grep -c "/${release_tags[0]}$" "$c/requests" || true)" 1 "$app/$mode/$variant deployment requests raw selected identity"
  else
    check "$(cmp -s "$c/executable-before" "$c$release_executable" && printf same || printf changed)" same "$app/$mode/$variant prior runtime unchanged"
    check "$(cmp -s "$c/marker-before" "$c/home/.$app" && printf same || printf changed)" same "$app/$mode/$variant prior marker unchanged"
    check "$(stat -c %s "$c/downloads")" 0 "$app/$mode/$variant no deployment"
    check "$(stat -c %s "$c/services")" 0 "$app/$mode/$variant no stop/start"
    if [[ "$expected" != 0 ]]; then
      check "$(cat "$c/state/$pending_key")" normal "$app/$mode/$variant exact failure retains pending"
      check "$(grep -cE 'No update (required|available)|Updated successfully!' "$c/output" || true)" 0 "$app/$mode/$variant error cannot report successful no-op"
    fi
  fi
  case "$fault:${release_providers[0]}" in
    checker17:codeberg) check "$(cat "$c/faults")" dependency17 "$app dependency failure reached actual checker" ;;
    extract-one:codeberg) check "$(cat "$c/faults")" extraction1 "$app failed actual tag extraction" ;;
  esac
  sha256sum "$c/local/sbin/update" > "$c/updater-before-retry"
}
runtime_hooks_assert() { release_outcomes_assert; }

runtime_hooks_retry_assert() {
  release_outcomes_state_assert
  release_outcomes_selected_assert
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/updater-before-retry")" "$app/$mode/$variant fresh retry uses identical frozen updater"
  check "$(grep -c 'redoing it' "$c/retry-output" || true)" 1 "$app/$mode/$variant fresh retry admits real pending"
  check "$(wc -l < "$c/attempt-latest")" 1 "$app/$mode/$variant retry selects latest once"
}
