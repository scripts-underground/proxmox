#!/usr/bin/env bash
# Actual frozen hook and real local Git; external service/filesystem faults only.
# These state manifests do not qualify PHP or the running application.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/harness.sh"
app=kanboard
script_type=lxc
variants=()
hook_paths=(/var/www/html/kanboard application /var/lib/scripts-underground recovery-root)

kanboard_fixture_git() {
  env GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
    git -c user.name=Fixture -c user.email=fixture@example.invalid "$@"
}

kanboard_state_manifest() {
  python3 - "$c" << 'PY'
import hashlib
import json
from pathlib import Path
import stat
import sys


def capture(path, records):
    metadata = path.lstat()
    row = [str(path), metadata.st_dev, metadata.st_ino, metadata.st_mode,
           metadata.st_uid, metadata.st_gid, metadata.st_mtime_ns]
    if stat.S_ISLNK(metadata.st_mode):
        row.append(str(path.readlink()))
    elif stat.S_ISREG(metadata.st_mode):
        row.append(hashlib.sha256(path.read_bytes()).hexdigest())
    records.append(row)
    if stat.S_ISDIR(metadata.st_mode):
        for child in sorted(path.iterdir()):
            capture(child, records)


def main():
    case = Path(sys.argv[1])
    records = []
    for path in (case / 'application/data', case / 'application/config.php',
                 case / 'outside', case / 'mounted-source'):
        capture(path, records)
    print(json.dumps(records))


if __name__ == '__main__':
    main()
PY
}

kanboard_observe() {
  kanboard_state_manifest > "$c/$1-state" || return $?
  findmnt -rn -M "$c/application/data/files/mounted" -o ID,TARGET,SOURCE,FSROOT > "$c/$1-mount" || return $?
  pwd > "$c/$1-cwd"
}

kanboard_journal_observe() {
  local event=$1 service=$2 destination="$c/journal-$1-$2"
  printf '%s %s\n' "$event" "$service" >> "$c/journal-order"
  command cp -- "$c/recovery-root/kanboard-recovery/services" "$destination" || return $?
  stat -c '%u %a %h %F' -- "$c/recovery-root/kanboard-recovery/services" > "$destination.metadata"
}

runtime_hooks_model() {
  export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
  # Trace-only seam: every Git operation and every failure is native Git.
  git() {
    printf 'git %s\n' "$*" >> "$c/order"
    command git "$@"
  }
  msg_info() { printf 'info %s\n' "$*"; }
  msg_ok() { printf 'ok %s\n' "$*"; }
  msg_error() { printf 'error %s\n' "$*" >&2; }
  msg_warn() { printf 'warn %s\n' "$*"; }
  # Observe before namespace exit through the real framework's existing success
  # and failure cleanup callbacks. The EXIT/status/pending owner stays unchanged.
  cleanup_lxc() { kanboard_observe after; }
  ensure_log_on_host() { kanboard_observe after; }
  # Faults affect native filesystem operations at the journal boundary only.
  mktemp() {
    case "$*" in
      "$c/recovery-root/kanboard-recovery/.services."*)
        printf 'stage\n' >> "$c/journal-order"
        [[ "$APP_FAULT" != publish-temp ]] || return 50
        : > "$c/publishing"
        ;;
    esac
    command mktemp "$@"
  }
  printf() {
    if [[ "$APP_FAULT" == publish-write && -f "$c/publishing" && "${2:-}" == kanboard-service-recovery-v1 ]]; then
      builtin printf 'kanboard-service-recovery-v1\nphp'
      return 51
    fi
    builtin printf "$@"
  }
  chmod() {
    if [[ "${!#}" == "$c/recovery-root/kanboard-recovery/".services.* && "$APP_FAULT" == publish-mode ]]; then return 57; fi
    command chmod "$@"
  }
  mv() {
    if [[ "${!#}" == "$c/recovery-root/kanboard-recovery/services" ]]; then
      printf 'publish\n' >> "$c/journal-order"
      [[ "$APP_FAULT" != publish-rename ]] || return 53
    fi
    command mv "$@"
  }
  sync() {
    local target=${!#}
    case "$target" in
      "$c/recovery-root/kanboard-recovery/".services.*)
        [[ "$#" == 2 && "$1" == -f ]] || return 91
        printf 'sync-stage\n' >> "$c/journal-order"
        [[ "$APP_FAULT" != publish-sync ]] || return 52
        ;;
      "$c/recovery-root/kanboard-recovery")
        [[ "$#" == 2 && "$1" == -f ]] || return 91
        if [[ -e "$target/services" ]]; then
          printf 'sync-published\n' >> "$c/journal-order"
          [[ "$APP_FAULT" != publish-directory ]] || return 54
        else
          printf 'sync-retired\n' >> "$c/journal-order"
          [[ "$APP_FAULT" != retire-sync ]] || return 56
        fi
        ;;
    esac
    command sync "$@"
  }
  rm() {
    if [[ "${!#}" == "$c/recovery-root/kanboard-recovery/services" ]]; then
      printf 'retire\n' >> "$c/journal-order"
      [[ "$APP_FAULT" != retire-unlink ]] || return 55
    fi
    command rm "$@"
  }
  cmp() {
    if [[ "$APP_FAULT" == journal-read && "$*" == *"$c/recovery-root/kanboard-recovery/services"* ]]; then return 2; fi
    command cmp "$@"
  }
  systemctl() {
    local action=$1 service=${!#} state stage=before
    [[ "$service" == php8.4-fpm || "$service" == nginx ]] || return 91
    [[ ! -f "$c/restoring-$service" ]] || stage=after
    case "$action" in
      show)
        [[ "$#" == 4 && "$2" == --property=ActiveState && "$3" == --value ]] || return 91
        printf 'show %s %s\n' "$stage" "$service" >> "$c/order"
        if [[ "$stage" == before && "$service" == nginx && "$APP_FAULT" == query ]]; then
          printf 'active\n'
          return 43
        fi
        if [[ "$stage" == after && "$service" == php8.4-fpm && "$APP_FAULT" == readback-query ]]; then
          printf 'active\n'
          return 46
        fi
        state=$(cat "$c/service-$service") || return $?
        printf '%s\n' "$state"
        ;;
      stop)
        [[ "$#" == 2 ]] || return 91
        printf 'stop %s\n' "$service" >> "$c/order"
        kanboard_journal_observe stop "$service" || return $?
        # A failed native stop can still have stopped this service.
        printf 'inactive\n' > "$c/service-$service"
        if [[ "$APP_FAULT" == abrupt-stop && "$service" == php8.4-fpm ]]; then exit 73; fi
        case "$APP_FAULT:$service" in
          stop-first:php8.4-fpm | stop-and-start:php8.4-fpm | stop-second:nginx) return 44 ;;
        esac
        ;;
      start)
        [[ "$#" == 2 ]] || return 91
        printf 'start %s\n' "$service" >> "$c/order"
        kanboard_journal_observe start "$service" || return $?
        : > "$c/restoring-$service"
        case "$APP_FAULT:$service" in
          start:php8.4-fpm | start-inactive:php8.4-fpm | start-both:php8.4-fpm | stop-and-start:php8.4-fpm | merge-and-start:php8.4-fpm) return 45 ;;
          start-second:nginx | start-both:nginx) return 47 ;;
          start-partial:php8.4-fpm)
            printf 'active\n' > "$c/service-$service"
            return 45
            ;;
          readback-inactive:php8.4-fpm) return 0 ;;
          readback-transient:php8.4-fpm)
            printf 'activating\n' > "$c/service-$service"
            return 0
            ;;
        esac
        printf 'active\n' > "$c/service-$service"
        ;;
      *) return 91 ;;
    esac
  }
  mount --bind "$c/mounted-source" "$c/application/data/files/mounted"
  rm -f "$c/after-state" "$c/after-mount" "$c/after-cwd"
  kanboard_observe before
}

kanboard_fixture_setup() {
  mkdir -p "$c/seed/data" "$c/outside" "$c/mounted-source" "$c/tmp"
  : > "$c/order"
  : > "$c/journal-order"
  : > "$c/stdin"
  # Relevant native ignore patterns from kanboard/main/.gitignore. They are
  # committed upstream in this fixture, not supplied as local exclude policy.
  cat > "$c/seed/.gitignore" << 'IGNORE'
*.sqlite
*.sqlite-journal
*.sqlite-shm
*.sqlite-wal
data/files
data/cache
data/config.php
/config.php
/ignored-collision.txt
IGNORE
  printf 'tracked old application\n' > "$c/seed/index.php"
  printf 'tracked data directory\n' > "$c/seed/data/.gitkeep"
  kanboard_fixture_git init --bare --initial-branch=main "$c/remote.git" > "$c/setup.log" 2>&1
  kanboard_fixture_git -C "$c/seed" init --initial-branch=main >> "$c/setup.log" 2>&1
  kanboard_fixture_git -C "$c/seed" add . >> "$c/setup.log" 2>&1
  kanboard_fixture_git -C "$c/seed" commit -m 'Fixture baseline' >> "$c/setup.log" 2>&1
  kanboard_fixture_git -C "$c/seed" remote add origin "$c/remote.git"
  kanboard_fixture_git -C "$c/seed" push -u origin main >> "$c/setup.log" 2>&1
  kanboard_fixture_git clone "$c/remote.git" "$c/application" >> "$c/setup.log" 2>&1
  kanboard_fixture_git -C "$c/application" rev-parse HEAD > "$c/old-head"
  mkdir -p "$c/application/data/files/nested" "$c/application/data/files/mounted" "$c/application/data/cache/nested"
  printf 'attachment\0retained\n' > "$c/application/data/files/nested/attachment.bin"
  printf 'cache\0retained\n' > "$c/application/data/cache/nested/entry"
  local suffix
  for suffix in '' -journal -wal -shm; do
    printf 'sqlite%s\0retained\n' "$suffix" > "$c/application/data/db.sqlite$suffix"
  done
  printf 'touch %q\n' "$c/config-was-executed" > "$c/application/config.php"
  printf 'touch %q\n' "$c/config-was-executed" > "$c/application/data/config.php"
  printf 'outside sentinel\n' > "$c/outside/sentinel"
  printf 'mounted sentinel\0retained\n' > "$c/mounted-source/sentinel"
  ln -s "$c/outside/sentinel" "$c/application/data/files/outside-link"
  chmod 0710 "$c/application/data/files/nested" "$c/mounted-source"
  chmod 0640 "$c/application/data/files/nested/attachment.bin"
  chmod 0600 "$c/application/config.php" "$c/application/data/config.php" "$c/application/data/db.sqlite"
  command chown 12345:12346 "$c/application/data/files/nested/attachment.bin" "$c/application/config.php" "$c/mounted-source/sentinel"
  command chown -h 12345:12346 "$c/application/data/files/outside-link"
  printf 'active\n' > "$c/service-php8.4-fpm"
  printf 'active\n' > "$c/service-nginx"
  case "$fault" in
    inactive) printf 'inactive\n' > "$c/service-php8.4-fpm" ;;
    failed) printf 'failed\n' > "$c/service-nginx" ;;
    start-inactive) printf 'inactive\n' > "$c/service-nginx" ;;
    stopped)
      printf 'inactive\n' > "$c/service-php8.4-fpm"
      printf 'failed\n' > "$c/service-nginx"
      ;;
    transient-*) printf '%s\n' "${fault#transient-}" > "$c/service-nginx" ;;
    unknown) printf 'unknown-state\n' > "$c/service-nginx" ;;
    empty) : > "$c/service-nginx" ;;
    multiline) printf 'active\ninactive\n' > "$c/service-nginx" ;;
  esac
  command cp "$c/service-php8.4-fpm" "$c/initial-php8.4-fpm"
  command cp "$c/service-nginx" "$c/initial-nginx"
  : > "$c/expected-journal"
  local -a active=()
  for suffix in php8.4-fpm nginx; do
    [[ "$(cat "$c/initial-$suffix")" != active ]] || active+=("$suffix")
  done
  if ((${#active[@]})); then printf '%s\n' kanboard-service-recovery-v1 "${active[@]}" > "$c/expected-journal"; fi
  if [[ "$fault" != no-update && "$fault" != dirty-no-update ]]; then
    printf 'tracked new application\n' > "$c/seed/index.php"
    if [[ "$fault" == untracked-conflict ]]; then printf 'incoming tracked bytes\n' > "$c/seed/collision.txt"; fi
    if [[ "$fault" == ignored-conflict ]]; then
      printf 'incoming tracked bytes\n' > "$c/seed/ignored-collision.txt"
      kanboard_fixture_git -C "$c/seed" add -f ignored-collision.txt >> "$c/setup.log" 2>&1
    fi
    kanboard_fixture_git -C "$c/seed" add . >> "$c/setup.log" 2>&1
    kanboard_fixture_git -C "$c/seed" commit -m 'Fixture update' >> "$c/setup.log" 2>&1
    kanboard_fixture_git -C "$c/seed" push origin main >> "$c/setup.log" 2>&1
  fi
  case "$fault" in
    fetch) mv "$c/remote.git" "$c/remote.offline" ;;
    diff) kanboard_fixture_git -C "$c/application" symbolic-ref HEAD refs/heads/unborn ;;
    tracked-conflict | merge-and-start | dirty-no-update) printf 'operator tracked change\n' > "$c/application/index.php" ;;
    untracked-conflict) printf 'operator untracked bytes\n' > "$c/application/collision.txt" ;;
    ignored-conflict) printf 'operator ignored bytes\n' > "$c/application/ignored-collision.txt" ;;
  esac
}

kanboard_preservation_assert() {
  check "$(cmp -s "$c/before-state" "$c/after-state" && printf same || printf different)" same "$variant bytes, inode, modes, owners, links and nested mount data retained"
  check "$(test -s "$c/before-mount" && cmp -s "$c/before-mount" "$c/after-mount" && printf same || printf different)" same "$variant same mount identity in hook namespace"
  check "$(cmp -s "$c/before-cwd" "$c/after-cwd" && printf same || printf different)" same "$variant helper leaves framework cwd unchanged"
  check "$(test -e "$c/config-was-executed" && printf executed || printf inert)" inert "$variant configuration remains data"
}

kanboard_outcome_assert() {
  local label="$app/$mode/$variant" service desired expected_code='tracked old application' changed=no
  case "$fault" in
    none | inactive | failed | stopped | start | start-inactive | start-second | start-both | start-partial | readback-query | readback-inactive | readback-transient | retire-unlink | retire-sync) changed=yes ;;
  esac
  [[ "$changed" != yes ]] || expected_code='tracked new application'
  case "$fault" in tracked-conflict | merge-and-start | dirty-no-update) expected_code='operator tracked change' ;; esac
  check "$(cat "$c/application/index.php")" "$expected_code" "$label actual tracked application bytes"
  if [[ "$fault" == untracked-conflict ]]; then
    check "$(cat "$c/application/collision.txt")" 'operator untracked bytes' "$label Git refuses untracked overwrite"
  fi
  if [[ "$fault" == ignored-conflict ]]; then
    check "$(cat "$c/application/ignored-collision.txt")" 'operator ignored bytes' "$label Git refuses ignored overwrite"
  fi
  if [[ "$fault" != diff ]]; then
    local head
    head=$(kanboard_fixture_git -C "$c/application" rev-parse HEAD)
    if [[ "$changed" == yes ]]; then
      check "$head" "$(kanboard_fixture_git -C "$c/seed" rev-parse HEAD)" "$label upstream commit consumed"
    else
      check "$head" "$(cat "$c/old-head")" "$label prior commit retained"
    fi
  fi
  for service in php8.4-fpm nginx; do
    desired=$(cat "$c/initial-$service")
    case "$fault:$service" in
      start:php8.4-fpm | start-inactive:php8.4-fpm | start-both:* | stop-and-start:php8.4-fpm | merge-and-start:php8.4-fpm | readback-inactive:php8.4-fpm | start-second:nginx | abrupt-stop:php8.4-fpm) desired=inactive ;;
      readback-transient:php8.4-fpm) desired=activating ;;
    esac
    check "$(cat "$c/service-$service")" "$desired" "$label final $service state"
  done
  check "$(test -e "$c/state/$pending_key" && printf present || printf absent)" "$([[ "$expected" == 0 ]] && printf absent || printf present)" "$label pending matches outcome"
  if [[ "$expected" != 0 ]]; then
    check "$(grep -Ec '^ok (Updated successfully!|Kanboard is up to date)$' "$c/output" || true)" 0 "$label no false success"
  else
    check "$(grep -Ec '^ok (Updated successfully!|Kanboard is up to date)$' "$c/output" || true)" 1 "$label one success"
  fi
  if [[ "$fault" == stop-and-start || "$fault" == merge-and-start ]]; then
    check "$(grep -c 'failed (status 45)' "$c/output" || true)" 1 "$label restoration failure diagnosed alongside primary"
    check "$(grep -c 'failed (status ' "$c/output" || true)" 2 "$label both failure statuses diagnosed"
  fi
  python3 - "$c" "$fault" << 'PY'
from pathlib import Path
import sys


def main():
    case, fault = Path(sys.argv[1]), sys.argv[2]
    actual = (case / 'order').read_text().splitlines()
    expected = ['git fetch origin main']
    if fault != 'fetch':
        expected.append('git diff --quiet HEAD origin/main')
    if fault not in ('fetch', 'diff', 'no-update', 'dirty-no-update'):
        expected += ['show before php8.4-fpm', 'show before nginx']
        if fault not in ('query', 'unknown', 'empty', 'multiline') and not fault.startswith(('transient-', 'publish-')):
            active = [name for name in ('php8.4-fpm', 'nginx')
                      if (case / ('initial-' + name)).read_text().strip() == 'active']
            for name in active:
                expected.append('stop ' + name)
                if fault in ('stop-first', 'stop-and-start', 'abrupt-stop') or fault == 'stop-second' and name == 'nginx':
                    break
            if fault not in ('stop-first', 'stop-second', 'stop-and-start', 'abrupt-stop'):
                expected.append('git merge --ff-only --no-overwrite-ignore origin/main')
            if fault != 'abrupt-stop':
                for name in active:
                    expected += ['start ' + name, 'show after ' + name]
    assert actual == expected, (fault, actual, expected)


if __name__ == '__main__':
    main()
PY
}

kanboard_journal_assert() {
  local retained=absent file
  case "$fault" in
    start | start-inactive | start-second | start-both | start-partial | stop-and-start | merge-and-start | readback-* | abrupt-stop | publish-directory | retire-unlink) retained=present ;;
  esac
  file="$c/recovery-root/kanboard-recovery/services"
  check "$(test -e "$file" && printf present || printf absent)" "$retained" "$variant journal retention matches outcome"
  if [[ "$retained" == present ]]; then
    check "$(cmp -s "$file" "$c/expected-journal" && printf same || printf different)" same "$variant complete original obligation retained"
    check "$(stat -c '%u %a %h %F' "$file")" '0 600 1 regular file' "$variant journal metadata"
  fi
  local -a observations=("$c"/journal-stop-* "$c"/journal-start-*)
  for file in "${observations[@]}"; do
    [[ -f "$file" && "$file" != *.metadata ]] || continue
    check "$(cmp -s "$file" "$c/expected-journal" && printf same || printf different)" same "$variant full journal before ${file##*/}"
    check "$(cat "$file.metadata")" '0 600 1 regular file' "$variant private metadata before ${file##*/}"
  done
  check "$(find "$c/recovery-root" -name '.services.*' -print | wc -l)" 0 "$variant no invocation-owned stages left"
  check "$(stat -c '%u %a %F' "$c/recovery-root")" '0 700 directory' "$variant private created ancestor"
  check "$(stat -c '%u %a %F' "$c/recovery-root/kanboard-recovery")" '0 700 directory' "$variant private created recovery directory"
  if [[ "$fault" == stopped ]]; then check "$(cat "$c/journal-order")" '' "$variant empty active set creates no obligation"; fi
  python3 - "$c" << 'PY'
from pathlib import Path
import sys


def main():
    events = (Path(sys.argv[1]) / 'journal-order').read_text().splitlines()
    stops = [i for i, event in enumerate(events) if event.startswith('stop ')]
    if stops:
        assert events[:4] == ['stage', 'sync-stage', 'publish', 'sync-published'], events
        assert min(stops) >= 4, events
    if 'retire' in events:
        assert any(event.startswith('start ') for event in events[:events.index('retire')]), events


if __name__ == '__main__':
    main()
PY
}

kanboard_failed_recovery_retry() {
  local updater_before=$1 status=0 metadata service
  command cp "$c/recovery-root/kanboard-recovery/services" "$c/retry-obligation"
  metadata=$(stat -c '%d %i %u %g %a %h %s %Y' "$c/recovery-root/kanboard-recovery/services")
  for service in php8.4-fpm nginx; do
    command cp "$c/service-$service" "$c/failed-retry-initial-$service"
  done
  rm -f "$c/restoring-php8.4-fpm" "$c/restoring-nginx"
  : > "$c/order"
  # Even failed/inactive current state does not erase a previously owned set.
  printf 'failed\n' > "$c/service-php8.4-fpm"
  runtime_hooks_invoke update start "$c/failed-retry-output" "$c/failed-retry.log" "$c/failed-retry-errors.log" || status=$?
  check "$status" 45 "$variant recovery failure aborts cold retry"
  check "$(sha256sum "$c/local/sbin/update")" "$updater_before" "$variant failed recovery uses identical command"
  check "$(grep -c '^git ' "$c/order" || true)" 0 "$variant failed recovery performs no Git operation"
  check "$(cmp -s "$c/retry-obligation" "$c/recovery-root/kanboard-recovery/services" && printf same || printf different)" same "$variant failed recovery retains every journal member"
  check "$(stat -c '%d %i %u %g %a %h %s %Y' "$c/recovery-root/kanboard-recovery/services")" "$metadata" "$variant failed recovery preserves journal identity and metadata"
  check "$(test -e "$c/state/$pending_key" && printf present || printf absent)" present "$variant failed recovery keeps framework pending"
  check "$(grep -Ec '^ok (Updated successfully!|Kanboard is up to date)$' "$c/failed-retry-output" || true)" 0 "$variant failed recovery has no success"
  for service in php8.4-fpm nginx; do
    if ! grep -qxF "$service" "$c/retry-obligation"; then
      check "$(cat "$c/service-$service")" "$(cat "$c/failed-retry-initial-$service")" "$variant failed recovery leaves unowned $service untouched"
    fi
  done
  python3 - "$c" << 'PY'
from pathlib import Path
import sys


def main():
    case = Path(sys.argv[1])
    saved = (case / 'retry-obligation').read_text().splitlines()[1:]
    expected = [event for name in saved for event in ('start ' + name, 'show after ' + name)]
    events = (case / 'order').read_text().splitlines()
    assert events == expected, (events, expected)


if __name__ == '__main__':
    main()
PY
  kanboard_preservation_assert
}

kanboard_retry() {
  local original=$fault updater_before retry_status=0
  updater_before=$(sha256sum "$c/local/sbin/update")
  case "$original" in
    fetch) mv "$c/remote.offline" "$c/remote.git" ;;
    diff) kanboard_fixture_git -C "$c/application" symbolic-ref HEAD refs/heads/main ;;
    tracked-conflict | merge-and-start)
      mv "$c/application/index.php" "$c/operator-index.saved"
      kanboard_fixture_git -C "$c/application" show HEAD:index.php > "$c/application/index.php"
      ;;
    untracked-conflict) mv "$c/application/collision.txt" "$c/operator-collision.saved" ;;
    ignored-conflict) mv "$c/application/ignored-collision.txt" "$c/operator-ignored.saved" ;;
    transient-* | unknown | empty | multiline) printf 'active\n' > "$c/service-nginx" ;;
  esac
  if [[ -f "$c/recovery-root/kanboard-recovery/services" ]]; then
    kanboard_failed_recovery_retry "$updater_before"
    command cp "$c/recovery-root/kanboard-recovery/services" "$c/retry-obligation"
  else
    : > "$c/retry-obligation"
  fi
  # Remove only observation flags/fault inputs; keep partial service/Git effects.
  rm -f "$c/restoring-php8.4-fpm" "$c/restoring-nginx"
  command cp "$c/service-php8.4-fpm" "$c/retry-initial-php8.4-fpm"
  command cp "$c/service-nginx" "$c/retry-initial-nginx"
  : > "$c/order"
  runtime_hooks_invoke update none "$c/retry-output" "$c/retry.log" "$c/retry-errors.log" || retry_status=$?
  check "$retry_status" 0 "$variant cold retry after withdrawing fault"
  check "$(sha256sum "$c/local/sbin/update")" "$updater_before" "$variant identical frozen updater on retry"
  check "$(test -e "$c/state/$pending_key" && printf present || printf absent)" absent "$variant retry clears pending"
  check "$(test -e "$c/recovery-root/kanboard-recovery/services" && printf present || printf absent)" absent "$variant retry retires service journal"
  check "$(cat "$c/application/index.php")" 'tracked new application' "$variant retry consumes new tracked bytes"
  check "$(grep -c 'redoing it' "$c/retry-output" || true)" 1 "$variant framework admits pending retry"
  case "$original" in
    tracked-conflict | merge-and-start) check "$(cat "$c/operator-index.saved")" 'operator tracked change' "$variant conflict withdrawal retains operator bytes" ;;
    untracked-conflict) check "$(cat "$c/operator-collision.saved")" 'operator untracked bytes' "$variant conflict withdrawal retains untracked bytes" ;;
    ignored-conflict) check "$(cat "$c/operator-ignored.saved")" 'operator ignored bytes' "$variant conflict withdrawal retains ignored bytes" ;;
  esac
  local service desired
  for service in php8.4-fpm nginx; do
    desired=$(cat "$c/retry-initial-$service")
    if grep -qxF "$service" "$c/retry-obligation"; then desired=active; fi
    check "$(cat "$c/service-$service")" "$desired" "$variant retry restores saved or current active $service"
    if [[ "$desired" != active ]]; then
      check "$(grep -Ec "^(stop|start) $service$" "$c/order" || true)" 0 "$variant retry does not acquire an inactive service"
    fi
  done
  python3 - "$c" << 'PY'
from pathlib import Path
import sys


def main():
    case = Path(sys.argv[1])
    saved = (case / 'retry-obligation').read_text().splitlines()[1:]
    events = (case / 'order').read_text().splitlines()
    recovery = [event for name in saved for event in ('start ' + name, 'show after ' + name)]
    assert events[:len(recovery)] == recovery, events
    assert events[len(recovery):len(recovery) + 2] == ['git fetch origin main', 'git diff --quiet HEAD origin/main'], events


if __name__ == '__main__':
    main()
PY
  kanboard_preservation_assert
}

kanboard_journal_manifest() {
  python3 - "$c/recovery-root" << 'PY'
import hashlib
import json
from pathlib import Path
import stat
import sys


def capture(path, rows):
    metadata = path.lstat()
    row = [str(path), metadata.st_ino, metadata.st_mode, metadata.st_uid,
           metadata.st_gid, metadata.st_nlink, metadata.st_mtime_ns]
    if stat.S_ISLNK(metadata.st_mode):
        row.append(str(path.readlink()))
    elif stat.S_ISREG(metadata.st_mode):
        row.append(hashlib.sha256(path.read_bytes()).hexdigest())
    rows.append(row)
    if stat.S_ISDIR(metadata.st_mode):
        for child in sorted(path.iterdir()):
            capture(child, rows)


def main():
    rows = []
    capture(Path(sys.argv[1]), rows)
    print(json.dumps(rows))


if __name__ == '__main__':
    main()
PY
}

kanboard_invalid_journal_cases() {
  local case_fault journal
  for case_fault in journal-empty journal-header journal-version journal-duplicate journal-unknown journal-truncated journal-trailing journal-reversed journal-nul journal-symlink journal-directory journal-fifo journal-mode journal-owner journal-links journal-parent-mode journal-parent-owner journal-parent-symlink journal-parent-file journal-read; do
    fault=$case_fault variant=$case_fault role=update
    c="$work/$mode-$case_fault"
    kanboard_fixture_setup
    runtime_hooks_prepare
    mkdir -m 0700 "$c/recovery-root" "$c/recovery-root/kanboard-recovery"
    journal="$c/recovery-root/kanboard-recovery/services"
    command cp "$c/expected-journal" "$journal"
    chmod 0600 "$journal"
    case "$fault" in
      journal-empty) : > "$journal" ;;
      journal-header) printf 'kanboard-service-recovery-v1\n' > "$journal" ;;
      journal-version) printf 'kanboard-service-recovery-v2\nphp8.4-fpm\n' > "$journal" ;;
      journal-duplicate) printf 'kanboard-service-recovery-v1\nphp8.4-fpm\nphp8.4-fpm\n' > "$journal" ;;
      journal-unknown) printf 'kanboard-service-recovery-v1\ntouch %s\n' "$c/journal-was-executed" > "$journal" ;;
      journal-truncated) printf 'kanboard-service-recovery-v1\nphp8.4-fpm' > "$journal" ;;
      journal-trailing) printf '\n' >> "$journal" ;;
      journal-reversed) printf 'kanboard-service-recovery-v1\nnginx\nphp8.4-fpm\n' > "$journal" ;;
      journal-nul) printf '\0' >> "$journal" ;;
      journal-symlink)
        mv "$journal" "$c/external-journal"
        ln -s "$c/external-journal" "$journal"
        ;;
      journal-directory | journal-fifo)
        rm "$journal"
        if [[ "$fault" == journal-directory ]]; then mkdir "$journal"; else mkfifo "$journal"; fi
        ;;
      journal-mode) chmod 0640 "$journal" ;;
      journal-owner) command chown 12345:12346 "$journal" ;;
      journal-links) ln "$journal" "$c/external-journal" ;;
      journal-parent-mode) chmod 0770 "$c/recovery-root" ;;
      journal-parent-owner) command chown 12345:12346 "$c/recovery-root/kanboard-recovery" ;;
      journal-parent-symlink)
        mv "$c/recovery-root/kanboard-recovery" "$c/external-journal-directory"
        ln -s "$c/external-journal-directory" "$c/recovery-root/kanboard-recovery"
        ;;
      journal-parent-file)
        mv "$c/recovery-root/kanboard-recovery" "$c/external-journal-directory"
        printf 'not a directory\n' > "$c/recovery-root/kanboard-recovery"
        ;;
    esac
    kanboard_journal_manifest > "$c/journal-before"
    rc=0 expected=69
    [[ "$fault" != journal-read ]] || expected=2
    runtime_hooks_invoke update "$fault" "$c/output" "$c/build.log" "$c/errors.log" || rc=$?
    check "$rc" "$expected" "$variant unsafe/unreadable journal refused"
    check "$(cat "$c/order")" '' "$variant refusal precedes all Git and service operations"
    check "$(test -e "$c/state/$pending_key" && printf present || printf absent)" present "$variant refusal retains pending"
    check "$(test -e "$c/journal-was-executed" && printf executed || printf inert)" inert "$variant journal is data only"
    check "$(grep -c '^error .*recovery' "$c/output" || true)" 1 "$variant explicit recovery diagnostic"
    kanboard_journal_manifest > "$c/journal-after"
    check "$(cmp -s "$c/journal-before" "$c/journal-after" && printf same || printf different)" same "$variant invalid journal preserved exactly"
    kanboard_preservation_assert
    # Withdraw the external fault without destroying its bytes or metadata.
    mv "$c/recovery-root" "$c/invalid-recovery.saved"
    mkdir -m 0700 "$c/recovery-root" "$c/recovery-root/kanboard-recovery"
    command cp "$c/expected-journal" "$journal"
    chmod 0600 "$journal"
    kanboard_retry
  done
}

kanboard_saved_singleton_case() {
  fault=none variant=saved-nginx role=update
  c="$work/$mode-saved-nginx"
  kanboard_fixture_setup
  runtime_hooks_prepare
  mkdir -m 0700 "$c/recovery-root" "$c/recovery-root/kanboard-recovery"
  printf 'kanboard-service-recovery-v1\nnginx\n' > "$c/expected-journal"
  command cp "$c/expected-journal" "$c/recovery-root/kanboard-recovery/services"
  chmod 0600 "$c/recovery-root/kanboard-recovery/services"
  printf 'failed\n' > "$c/service-php8.4-fpm"
  printf 'inactive\n' > "$c/service-nginx"
  rc=0
  runtime_hooks_invoke update none "$c/output" "$c/build.log" "$c/errors.log" || rc=$?
  check "$rc" 0 "$variant saved singleton recovered"
  check "$(cat "$c/service-php8.4-fpm")" failed "$variant unowned failed PHP unchanged"
  check "$(grep -Ec '^(start|stop) php8.4-fpm$' "$c/order" || true)" 0 "$variant no unowned PHP mutation"
  check "$(cat "$c/service-nginx")" active "$variant saved inactive nginx restored"
  check "$(cat "$c/application/index.php")" 'tracked new application' "$variant continues to Git after recovery"
  check "$(test -e "$c/recovery-root/kanboard-recovery/services" && printf present || printf absent)" absent "$variant retires both recovery and new-update obligations"
  check "$(test -e "$c/state/$pending_key" && printf present || printf absent)" absent "$variant clears pending"
  check "$(cat "$c/order")" $'start nginx\nshow after nginx\ngit fetch origin main\ngit diff --quiet HEAD origin/main\nshow before php8.4-fpm\nshow after nginx\nstop nginx\ngit merge --ff-only --no-overwrite-ignore origin/main\nstart nginx\nshow after nginx' "$variant recovery precedes code check and fresh update"
  check "$(grep -c '^sync-retired$' "$c/journal-order" || true)" 2 "$variant both journal retirements synced"
  kanboard_preservation_assert
}

runtime_hooks_more_cases() {
  local case_fault
  for mode in no yes; do
    for case_fault in none no-update dirty-no-update inactive failed stopped fetch diff tracked-conflict untracked-conflict ignored-conflict stop-first stop-second start start-inactive start-second start-both start-partial stop-and-start merge-and-start query transient-activating transient-deactivating transient-reloading transient-refreshing transient-maintenance unknown empty multiline readback-query readback-inactive readback-transient abrupt-stop publish-temp publish-mode publish-write publish-sync publish-rename publish-directory retire-unlink retire-sync; do
      fault=$case_fault variant=$case_fault role=update
      c="$work/$mode-$case_fault"
      kanboard_fixture_setup
      runtime_hooks_prepare
      rc=0 expected=0
      case "$fault" in
        fetch | diff) expected=128 ;;
        tracked-conflict | untracked-conflict | ignored-conflict | merge-and-start) expected=1 ;;
        stop-first | stop-second | stop-and-start) expected=44 ;;
        start | start-inactive | start-both | start-partial) expected=45 ;; start-second) expected=47 ;;
        query) expected=43 ;; readback-query) expected=46 ;;
        transient-* | unknown | empty | multiline | readback-inactive | readback-transient) expected=69 ;;
        abrupt-stop) expected=73 ;;
        publish-temp) expected=50 ;; publish-write) expected=51 ;; publish-sync) expected=52 ;;
        publish-rename) expected=53 ;; publish-directory) expected=54 ;; publish-mode) expected=57 ;;
        retire-unlink) expected=55 ;; retire-sync) expected=56 ;;
      esac
      runtime_hooks_invoke update "$fault" "$c/output" "$c/build.log" "$c/errors.log" || rc=$?
      check "$rc" "$expected" "$app/$mode/$variant exact cold hook status"
      kanboard_preservation_assert
      kanboard_outcome_assert
      kanboard_journal_assert
      [[ "$expected" == 0 ]] || kanboard_retry
    done
    kanboard_invalid_journal_cases
    kanboard_saved_singleton_case
  done
}

runtime_hooks_main "$@"
