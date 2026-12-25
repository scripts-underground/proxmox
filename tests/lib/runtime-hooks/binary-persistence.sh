#!/usr/bin/env bash
# Shared exact-executable consumer fixture. App inputs stay in discovered members;
# checker, provider, extraction, publication, pending and bundle owners stay real.
# Optional inputs: binary_service (app), binary_archive_format (tar.gz),
# binary_asset_amd64 (x86_64), binary_asset_arm64 (arm64),
# binary_archive_wrapper (release), binary_extra_paths (empty).
# shellcheck disable=SC2034,SC2154
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
script_type=lxc
variants=(selected wrapped no-update checker transport partial missing empty invalid member-empty member-link publish-binary publish-marker pending-same)
hook_paths=()
binary_consumers=(.env .data/database.sqlite .hidden-state 'operator data/database.sqlite' 'operator data/database.sqlite-wal' 'operator data/database.sqlite-shm' 'config/nested/operator settings' config/ssl/private.key 'unknown state' state-link/database.sqlite outside-link)
binary_extra_paths=()

runtime_hooks_variant() {
  case "$variant" in
    wrapped | checker | checker-one | checker22 | malformed | transport | partial | missing | empty | invalid | member-empty | member-link | publish-binary | publish-marker) fault=$variant ;;
  esac
}

binary_persistence_asset_arch() {
  local architecture
  architecture=$(uname -m) || return $?
  case "$architecture" in
    x86_64) architecture=${binary_asset_amd64:-x86_64} ;;
    aarch64) architecture=${binary_asset_arm64:-arm64} ;;
  esac
  printf '%s\n' "$architecture"
}

binary_persistence_asset() {
  local architecture
  architecture=$(binary_persistence_asset_arch) || return $?
  printf '%s%s%s\n' "$binary_asset_prefix" "$architecture" "$binary_asset_suffix"
}

binary_persistence_write_archive() {
  local destination=$1 tree=${2:-} member=${3:-.}
  case "${binary_archive_format:-tar.gz}" in
    tar.gz)
      if [[ -z "$tree" ]]; then tar -czf "$destination" --files-from /dev/null; else tar -czf "$destination" -C "$tree" "$member"; fi
      ;;
    zip)
      python3 - "$destination" "$tree" "$member" << 'PY'
from pathlib import Path
import stat
import sys
import zipfile


def add_entry(archive, path, root):
    name = path.relative_to(root).as_posix()
    metadata = path.lstat()
    if stat.S_ISLNK(metadata.st_mode):
        entry = zipfile.ZipInfo(name)
        entry.create_system = 3
        entry.external_attr = metadata.st_mode << 16
        archive.writestr(entry, str(path.readlink()).encode())
    elif stat.S_ISDIR(metadata.st_mode):
        archive.write(path, name + '/')
        for child in sorted(path.iterdir()):
            add_entry(archive, child, root)
    else:
        archive.write(path, name)


def write_zip(destination, tree, member):
    with zipfile.ZipFile(destination, 'w', compression=zipfile.ZIP_DEFLATED) as archive:
        if not tree:
            return
        root = Path(tree)
        if member == '.':
            for path in sorted(root.iterdir()):
                add_entry(archive, path, root)
        else:
            add_entry(archive, root / member, root)


if __name__ == '__main__':
    write_zip(*sys.argv[1:])
PY
      ;;
    *) return 65 ;;
  esac
}

binary_persistence_model() {
  : > "$c/attempt-requests"
  # Metadata and archive HTTP are modeled, not the release selection owner.
  curl() {
    local out='' format='' url='' tag=v2.0.0 body asset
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
    printf '%s\n' "$url" >> "$c/attempt-requests"
    case "$APP_FAULT" in
      checker) return 17 ;;
      checker-one) return 1 ;;
      checker22)
        # A failed transfer, not an HTTP refusal: without a status the selector
        # would rightly fall back to the repository's real Git tags.
        [[ -z "$format" ]] || printf 200
        return 22
        ;;
    esac
    case "$url" in
      "https://api.github.com/repos/$binary_repo/releases/latest")
        # A deployer that resolves latest again must not pass the selected-tag proof.
        [[ $(grep -c '/releases/latest$' "$c/attempt-requests") == 1 ]] || tag=v9.0.0
        ;;
      "https://api.github.com/repos/$binary_repo/releases/tags/"*) tag=${url##*/} ;;
      *) return 64 ;;
    esac
    asset=$(binary_persistence_asset) || return $?
    body="{\"tag_name\":\"$tag\",\"assets\":[{\"name\":\"$asset\",\"browser_download_url\":\"https://fixture.invalid/$tag/$asset\"}]}"
    [[ "$APP_FAULT" != malformed ]] || body='{"tag_name":null}'
    if [[ -n "$out" ]]; then printf '%s' "$body" > "$out"; else printf '%s' "$body"; fi
    [[ -z "$format" ]] || printf 200
  }
  curl_download() {
    printf '%s\n' "$2" >> "$c/downloads"
    [[ "$APP_FAULT" != transport ]] || return 22
    case "$APP_FAULT" in
      partial)
        # A native archive-header prefix precedes the failed external transfer.
        case "${binary_archive_format:-tar.gz}" in
          zip) printf 'PK\003' > "$1" || return $? ;;
          *) printf '\037\213\010' > "$1" || return $? ;;
        esac
        stat -c 'partial-bytes=%s' "$1" >> "$c/partial-writes" || return $?
        return 22
        ;;
      invalid) printf 'not an archive\n' > "$1" ;;
      empty) binary_persistence_write_archive "$1" ;;
      missing | member-empty | member-link) binary_persistence_write_archive "$1" "$c/archive-$APP_FAULT" ;;
      wrapped) binary_persistence_write_archive "$1" "$c/archive-wrapped" "${binary_archive_wrapper:-release}" ;;
      *) binary_persistence_write_archive "$1" "$c/payload" ;;
    esac
  }
  # Inject only the handled native rename failure, keeping the real publisher and
  # its marker-failure recovery. Every other filesystem operation remains native.
  mv() {
    local source=${*: -2:1} destination=${!#}
    if [[ ("$APP_FAULT" == publish-binary && "$source" == */.gh-binary.*/new && "$destination" == "$binary_root/$binary_member") ||
      ("$APP_FAULT" == publish-marker && "$source" == "$c/home/.gh-marker."* && "$destination" == "$c/home/.$app") ]]; then
      printf '%s\n' "$APP_FAULT" >> "$c/publication-faults"
      return 43
    fi
    command mv "$@"
  }
  chown() { command chown "$@"; }
  systemctl() {
    printf '%s\n' "$*" >> "$c/services"
    [[ "${!#}" == "${binary_service:-$app}" ]] || return 64
    case "$1" in
      stop) ;;
      start)
        "$binary_root/$binary_member" "$c$binary_root" "${binary_consumers[@]}" "${binary_extra_paths[@]}" > "$c/started-consumer"
        ;;
      *) return 64 ;;
    esac
  }
}
runtime_hooks_model() { binary_persistence_model; }

binary_persistence_write_executable() {
  local destination=$1 version=$2
  cat > "$destination" << 'EXECUTABLE'
#!/usr/bin/env bash
set -euo pipefail
# Controlled archive consumer, not a native application's configuration parser.
binary_persistence_read() {
  local version=$1 root=$2 path
  shift 2
  printf '%s\n' "$version"
  for path in "$@"; do
    printf 'READ %s\n' "$path"
    cat -- "$root/$path" || return $?
  done
}
EXECUTABLE
  printf 'binary_persistence_read %q "$@"\n' "$version" >> "$destination"
  chmod 0755 "$destination"
}

binary_persistence_manifest() {
  python3 - "$c" "$binary_root" "$binary_member" "$binary_external_root" "${binary_service:-$app}" << 'PY'
import hashlib
import json
from pathlib import Path
import stat
import sys


def capture(path, label, excluded, records):
    if path == excluded:
        return
    metadata = path.lstat()
    row = [label, stat.S_IFMT(metadata.st_mode), stat.S_IMODE(metadata.st_mode),
           metadata.st_uid, metadata.st_gid]
    if stat.S_ISLNK(metadata.st_mode):
        row.append(str(path.readlink()))
    elif stat.S_ISREG(metadata.st_mode):
        row.append(hashlib.sha256(path.read_bytes()).hexdigest())
    records.append(row)
    if stat.S_ISDIR(metadata.st_mode):
        for child in sorted(path.iterdir()):
            capture(child, label + '/' + child.name, excluded, records)


def main():
    case = Path(sys.argv[1])
    root = case / sys.argv[2].lstrip('/')
    member, external, service = sys.argv[3:6]
    records = []
    for path, label in ((root, 'application'), (case / 'external', 'external'),
                        (case / 'etc/systemd/system' / (service + '.service'), 'unit')):
        capture(path, label, root / member, records)
    if external:
        capture(case / external.lstrip('/'), 'default-data', root / member, records)
    print(json.dumps(records, ensure_ascii=True))


if __name__ == '__main__':
    main()
PY
}

runtime_hooks_setup() {
  local root="$c$binary_root" installed='installed v1.0.0' tree path
  for path in requests downloads publication-faults partial-writes; do : > "$c/$path"; done
  mkdir -p "$root/.data" "$root/operator data" "$root/config/nested" "$root/config/ssl"
  printf '%s' "$binary_configuration" > "$root/.env"
  printf 'default hidden database\n' > "$root/.data/database.sqlite"
  printf 'hidden operator state\n' > "$root/.hidden-state"
  printf 'custom database\n' > "$root/operator data/database.sqlite"
  printf 'custom WAL\n' > "$root/operator data/database.sqlite-wal"
  printf 'custom SHM\n' > "$root/operator data/database.sqlite-shm"
  printf 'nested operator configuration\n' > "$root/config/nested/operator settings"
  printf 'operator SSL key\n' > "$root/config/ssl/private.key"
  printf 'unrecognized ordinary state\n' > "$root/unknown state"
  printf 'external sentinel\n' > "$c/external/sentinel"
  ln -s 'operator data' "$root/state-link"
  ln -s "$c/external/sentinel" "$root/outside-link"
  chmod 0710 "$root/.data" "$root/operator data" "$root/config"
  chmod 0600 "$root/.env" "$root/config/ssl/private.key"
  command chown 12345:12346 "$root/.env" "$root/operator data" "$root/operator data/database.sqlite" "$root/config/ssl/private.key"
  for path in "${binary_extra_paths[@]}"; do
    if [[ "$path" == */* ]]; then mkdir -p "$root/${path%/*}"; fi
    printf 'operator persistent input %s\n' "$path" > "$root/$path"
    chmod 0600 "$root/$path"
    command chown 12345:12346 "$root/$path"
  done
  cat > "$c/etc/systemd/system/${binary_service:-$app}.service" << EOF
[Service]
WorkingDirectory=$binary_working_directory
EnvironmentFile=$binary_root/.env
ExecStart=$binary_root/$binary_member $binary_service_arguments
# operator-owned unit and custom arguments
EOF
  if [[ -n "$binary_external_root" ]]; then
    mkdir -p "$c$binary_external_root"
    printf 'default external database\n' > "$c$binary_external_root/sqlite.db"
    printf 'default external SSL key\n' > "$c$binary_external_root/hoodik.key.pem"
    chmod 0700 "$c$binary_external_root"
    chmod 0600 "$c$binary_external_root/hoodik.key.pem"
  fi
  case "$variant" in
    no-update | pending-same)
      printf '2.0.0\n' > "$c/home/.$app"
      installed='installed v2.0.0'
      ;;
    *) printf '1.0.0\n' > "$c/home/.$app" ;;
  esac
  [[ "$variant" != pending-same ]] || printf 'normal\n' > "$c/state/$pending_key"
  binary_persistence_write_executable "$root/$binary_member" "$installed"
  command cp -p "$root/$binary_member" "$c/executable-before"
  command cp -p "$c/home/.$app" "$c/marker-before"
  binary_persistence_manifest > "$c/state-before"
  "$root/$binary_member" "$root" "${binary_consumers[@]}" "${binary_extra_paths[@]}" > "$c/consumer-before"

  # Defaults deliberately conflict with hidden and custom paths, including both
  # links. Exact publication must ignore these and even unknown incoming names.
  command cp -a "$root/." "$c/payload/"
  rm -- "$c/payload/state-link" "$c/payload/outside-link"
  printf 'incoming link-name default\n' > "$c/payload/state-link"
  printf 'incoming external-link default\n' > "$c/payload/outside-link"
  while IFS= read -r -d '' path; do printf 'incoming default\n' > "$path"; done < <(find "$c/payload" -type f -print0)
  printf 'incoming-only defaults\n' > "$c/payload/incoming-only"
  binary_persistence_write_executable "$c/payload/$binary_member" 'selected v2.0.0'
  "$c/payload/$binary_member" "$root" "${binary_consumers[@]}" "${binary_extra_paths[@]}" > "$c/consumer-selected"
  for tree in missing member-empty member-link; do
    mkdir -p "$c/archive-$tree"
    command cp -a "$c/payload/." "$c/archive-$tree/"
    rm -- "$c/archive-$tree/$binary_member"
  done
  : > "$c/archive-member-empty/$binary_member"
  ln -s .env "$c/archive-member-link/$binary_member"
  mkdir -p "$c/archive-wrapped/${binary_archive_wrapper:-release}"
  command cp -a "$c/payload/." "$c/archive-wrapped/${binary_archive_wrapper:-release}/"
}

runtime_hooks_expected() {
  case "$fault" in
    checker) expected=17 ;;
    checker-one | checker22 | malformed) expected=22 ;;
    transport | partial) expected=250 ;;
    invalid) expected=251 ;;
    missing | member-empty | member-link) expected=252 ;;
    empty)
      expected=252
      # Native unzip rejects a valid empty ZIP; the real provider returns251.
      [[ "${binary_archive_format:-tar.gz}" != zip ]] || expected=251
      ;;
    publish-binary | publish-marker) expected=43 ;;
  esac
}

binary_persistence_state_assert() {
  local status=0
  binary_persistence_manifest > "$c/state-after" || status=$?
  check "$status" 0 "$app/$mode/$variant persistent tree remains readable"
  check "$(cmp -s "$c/state-before" "$c/state-after" && printf same || printf changed)" same "$app/$mode/$variant all state/config/unit names, bytes, modes, owners and links retained"
}

binary_persistence_consumer_assert() {
  local expected_consumer=$1 status=0
  "$c$binary_root/$binary_member" "$c$binary_root" "${binary_consumers[@]}" "${binary_extra_paths[@]}" > "$c/direct-consumer" || status=$?
  check "$status" 0 "$app/$mode/$variant fixture executable reads retained paths"
  check "$(cmp -s "$c/$expected_consumer" "$c/direct-consumer" && printf same || printf changed)" same "$app/$mode/$variant controlled fixture consumer observes expected version/config/data"
}

binary_persistence_selected_assert() {
  binary_persistence_consumer_assert consumer-selected
  check "$(cmp -s "$c/payload/$binary_member" "$c$binary_root/$binary_member" && printf same || printf changed)" same "$app/$mode/$variant selected executable bytes published"
  check "$(stat -c %a "$c$binary_root/$binary_member")" 755 "$app/$mode/$variant executable published with owner mode0755"
  check "$(cat "$c/home/.$app")" 2.0.0 "$app/$mode/$variant selected release marker published"
  check "$(cmp -s "$c/consumer-selected" "$c/started-consumer" && printf same || printf changed)" same "$app/$mode/$variant service-start fixture consumer sees selected version and retained files"
  check "$(grep -c '/v9.0.0/' "$c/downloads" || true)" 0 "$app/$mode/$variant moved latest never reaches download consumer"
}

runtime_hooks_assert() {
  binary_persistence_state_assert
  local latest=1 tags=1 asset
  case "$fault" in checker | checker-one | checker22) latest=3 ;; esac
  case "$variant" in checker | checker-one | checker22 | malformed | no-update) tags=0 ;; esac
  check "$(grep -c '/releases/latest$' "$c/requests" || true)" "$latest" "$app/$mode/$variant checker alone resolves latest"
  check "$(grep -c '/releases/tags/v2.0.0$' "$c/requests" || true)" "$tags" "$app/$mode/$variant provider consumes selected raw release"
  if [[ "$expected" == 0 && "$variant" != no-update ]]; then
    binary_persistence_selected_assert
    asset=$(binary_persistence_asset)
    check "$(cat "$c/downloads")" "https://fixture.invalid/v2.0.0/$asset" "$app/$mode/$variant unchanged architecture asset pattern selects archive"
    check "$(cat "$c/services")" "$(printf 'stop %s\nstart %s' "${binary_service:-$app}" "${binary_service:-$app}")" "$app/$mode/$variant ordinary service sequencing retained"
    [[ "$variant" != pending-same ]] || check "$(grep -c 'redoing it' "$c/output" || true)" 1 "$app/$mode/$variant pending forces same-version executable publication"
  else
    binary_persistence_consumer_assert consumer-before
    check "$(cmp -s "$c/executable-before" "$c$binary_root/$binary_member" && printf same || printf changed)" same "$app/$mode/$variant prior executable bytes retained"
    check "$(cmp -s "$c/marker-before" "$c/home/.$app" && printf same || printf changed)" same "$app/$mode/$variant prior release marker bytes retained"
    if [[ "$variant" == no-update || "$fault" == checker || "$fault" == checker-one || "$fault" == checker22 || "$fault" == malformed ]]; then
      check "$(stat -c %s "$c/downloads")" 0 "$app/$mode/$variant no archive download"
      check "$(stat -c %s "$c/services")" 0 "$app/$mode/$variant no service effects"
    else
      check "$(cat "$c/services")" "stop ${binary_service:-$app}" "$app/$mode/$variant publication failure never starts service"
    fi
    if [[ "$expected" != 0 ]]; then
      check "$(cat "$c/state/$pending_key")" normal "$app/$mode/$variant original failure retains pending outcome"
      check "$(grep -c 'Updated successfully!' "$c/output" || true)" 0 "$app/$mode/$variant failure has no update success"
    fi
  fi
  case "$fault" in
    partial) check "$(cat "$c/partial-writes")" 'partial-bytes=3' "$app/$mode/$variant failed transfer actually wrote a nonempty prefix" ;;
    publish-binary | publish-marker) check "$(cat "$c/publication-faults")" "$fault" "$app/$mode/$variant handled publication fault actually reached" ;;
  esac
  sha256sum "$c/local/sbin/update" > "$c/updater-before-retry"
  wc -l < "$c/requests" > "$c/requests-before-retry"
}

runtime_hooks_retry_assert() {
  binary_persistence_state_assert
  binary_persistence_selected_assert
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/updater-before-retry")" "$app/$mode/$variant retry executes identical frozen LXC updater"
  check "$(grep -c 'redoing it' "$c/retry-output" || true)" 1 "$app/$mode/$variant new process admits retained pending retry"
  local first
  first=$(cat "$c/requests-before-retry")
  check "$(tail -n +"$((first + 1))" "$c/requests" | grep -c '/releases/latest$' || true)" 1 "$app/$mode/$variant retry checker resolves latest once"
  check "$(tail -n +"$((first + 1))" "$c/requests" | grep -c '/releases/tags/v2.0.0$' || true)" 1 "$app/$mode/$variant retry provider binds checker-selected raw tag"
}
