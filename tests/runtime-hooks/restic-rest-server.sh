#!/usr/bin/env bash
# Native bcrypt and wrapped tar; actual HTTP/restic acceptance is a separate gate.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/release-executable.sh"
app=restic-rest-server
release_display='Restic REST Server'
release_component=rest-server
release_repo=restic/rest-server
release_service=rest-server
release_format=archive
release_root=/opt/rest-server
release_consumer=rest-server
release_resolves_identity=1
release_dependency_install='install -y apache2-utils'
release_persistent_paths=(data/backup data/private_key data/public_key 'custom state/operator-config')
release_executable_asset() { printf 'rest-server_%s_linux_%s.tar.gz\n' "${2#v}" "$1"; }
release_executable_member() { printf 'rest-server\n'; }

# Preserve the inherited representation cases and assertions. Fresh cases now
# produce their account; existing account persistence still belongs to updates.
for callback in runtime_hooks_variant runtime_hooks_setup runtime_hooks_expected runtime_hooks_assert runtime_hooks_retry_assert; do
  eval "$(declare -f "$callback" | sed "1s/$callback/restic_base_$callback/")"
done

runtime_hooks_variant() {
  restic_base_runtime_hooks_variant
  release_persistent_paths=(data/backup data/private_key data/public_key 'custom state/operator-config')
  if [[ "$role" == update ]]; then release_persistent_paths+=(data/.htpasswd); fi
}

restic_auth_model() {
  eval "$(declare -f ln | sed '1s/ln/restic_base_ln/')"
  eval "$(declare -f systemctl | sed '1s/systemctl/restic_base_systemctl/')"
  chown() { command chown "$@"; }
  openssl() {
    printf 'openssl %s\n' "$*" >> "$c/auth-argv"
    [[ "$*" == 'rand -hex 24' ]] || return 97
    printf 'entropy\n' >> "$c/auth-events"
    case "$APP_FAULT" in
      auth-entropy)
        cat "$c/entropy"
        return 40
        ;;
      auth-entropy-malformed) printf 'invalid\n' ;;
      *) cat "$c/entropy" ;;
    esac
  }
  htpasswd() {
    printf 'htpasswd' >> "$c/auth-argv"
    printf ' %q' "$@" >> "$c/auth-argv"
    printf '\n' >> "$c/auth-argv"
    if [[ "$1" == -B ]]; then
      printf 'hash\n' >> "$c/auth-events"
      command htpasswd "$@" || return $?
      [[ "$APP_FAULT" != auth-hash ]] || return 41
      if [[ "$APP_FAULT" == auth-hash-mismatch ]]; then
        command htpasswd -B -i -c "$4" admin <<< 'wrong-password' || return $?
      fi
    else
      printf 'verify\n' >> "$c/auth-events"
      [[ "$APP_FAULT" != auth-verify ]] || return 42
      command htpasswd "$@" || return $?
    fi
  }
  ln() {
    local destination=${!#} kind=''
    case "$destination" in
      "$c/root/rest-server.creds") kind=creds ;;
      /opt/rest-server/data/.htpasswd) kind=account ;;
    esac
    if [[ -n "$kind" ]]; then
      printf 'publish-%s\n' "$kind" >> "$c/auth-events"
      [[ "$APP_FAULT" != "auth-publish-$kind" ]] || return 43
      if [[ "$APP_FAULT" == "auth-race-$kind" ]]; then
        printf 'concurrent operator %s\n' "$kind" > "$destination"
        chmod 0640 "$destination"
        command cp -p "$destination" "$c/collision-before"
      fi
    fi
    restic_base_ln "$@"
  }
  systemctl() {
    if [[ "$APP_ROLE" == install && "$1" == enable ]]; then
      # Observe completed native authentication and one-link private finals at the
      # exact service boundary, not merely after the hook eventually returns.
      python3 "$ROOT/tests/lib/runtime-hooks/restic-auth.py" "$c" account > "$c/start-auth" || return $?
      printf 'start\n' >> "$c/auth-events"
    fi
    restic_base_systemctl "$@"
  }
  [[ "$APP_FAULT" != auth-trace ]] || set -x
}
runtime_hooks_model() {
  release_executable_model
  restic_auth_model
}

restic_auth_collision_setup() {
  local kind=$1 shape=$2 destination
  if [[ "$kind" == creds ]]; then destination="$c/root/rest-server.creds"; else destination="$c/opt/rest-server/data/.htpasswd"; fi
  case "$shape" in
    file) printf 'existing operator %s\n' "$kind" > "$destination" ;;
    empty) : > "$destination" ;;
    symlink)
      printf 'symlink target %s\n' "$kind" > "$c/collision-target"
      ln -s "$c/collision-target" "$destination"
      cp -p "$c/collision-target" "$c/collision-target-before"
      ;;
    dangling) ln -s "$c/absent-target" "$destination" ;;
  esac
  if [[ ! -L "$destination" ]]; then chmod 0640 "$destination"; fi
  cp -a "$destination" "$c/collision-before"
  stat -c '%a:%u:%g:%i' "$destination" > "$c/collision-metadata"
}

runtime_hooks_setup() {
  restic_base_runtime_hooks_setup
  local tag architecture asset kind
  if [[ "$role" == install ]]; then
    # Keep the archive's conflicting account default even though the fresh live
    # account must now be absent. Only the selected executable may be published.
    for tag in v1.5.0 v2.0.0 v9.0.0; do
      for architecture in amd64 arm64; do
        asset=$(release_executable_asset "$architecture" "$tag")
        for kind in payload missing wrong-member member-empty member-link; do
          printf 'incoming default\n' > "$c/$kind/$tag/$architecture/${asset%.tar.gz}/data/.htpasswd"
        done
      done
    done
  fi
  # Private fixed entropy input; assertions report verdicts, never these bytes.
  printf '%048d\n' 123456789 > "$c/entropy"
  chmod 0600 "$c/entropy"
  : > "$c/auth-events"
  : > "$c/auth-argv"
  if [[ "$role" == update ]]; then
    printf 'operator-owned credential bytes; not a generated file\n' > "$c/root/rest-server.creds"
    chmod 0640 "$c/root/rest-server.creds"
    chown 1234:2345 "$c/root/rest-server.creds" "$c/opt/rest-server/data/.htpasswd"
    cp -p "$c/root/rest-server.creds" "$c/credentials-before"
    stat -c '%a:%u:%g:%i' "$c/root/rest-server.creds" > "$c/credentials-metadata"
    stat -c '%a:%u:%g:%i' "$c/opt/rest-server/data/.htpasswd" > "$c/account-metadata"
  elif [[ "$release_scenario" == auth-existing-* ]]; then
    local tail=${release_scenario#auth-existing-}
    restic_auth_collision_setup "${tail%%-*}" "${tail#*-}"
  fi
}

runtime_hooks_expected() {
  restic_base_runtime_hooks_expected
  case "$release_scenario" in
    auth-entropy) expected=40 ;;
    auth-entropy-malformed | auth-existing-*) expected=65 ;;
    auth-hash) expected=41 ;;
    auth-hash-mismatch) expected=3 ;;
    auth-verify) expected=42 ;;
    auth-publish-*) expected=43 ;;
    auth-race-*) expected=1 ;;
  esac
}

restic_auth_private_assert() {
  local action=$1 result=0
  python3 "$ROOT/tests/lib/runtime-hooks/restic-auth.py" "$c" "$action" > "$c/private-verdict" || result=$?
  check "$result" 0 "$app/$variant private $action checks"
  check "$(find "$c/root" "$c/opt/rest-server/data" -maxdepth 1 \( -name '.rest-server.creds.*' -o -name '.htpasswd.*' \) | wc -l)" 0 "$app/$variant owned stages retired"
}

release_executable_fresh_assert() {
  restic_auth_private_assert account
  check "$(cat "$c/auth-events")" $'entropy\nhash\nverify\npublish-creds\npublish-account\nstart' "$app/$variant private publication before start"
  check "$(cat "$c/start-auth")" valid "$app/$variant native credential consumer at service start"
  check "$(cat "$c/packages")" 'install -y apache2-utils' "$app/$variant native credential dependency"
  check "$(grep '^ExecStart=' "$c/etc/systemd/system/rest-server.service")" 'ExecStart=/opt/rest-server/rest-server --path /opt/rest-server/data --listen :80' "$app/$variant authenticated HTTP/data path unchanged"
}

restic_auth_update_assert() {
  check "$(cmp -s "$c/credentials-before" "$c/root/rest-server.creds" && printf same || printf changed)" same "$app/$variant operator credential bytes preserved"
  check "$(stat -c '%a:%u:%g:%i' "$c/root/rest-server.creds")" "$(cat "$c/credentials-metadata")" "$app/$variant credential mode/owner/inode preserved"
  check "$(stat -c '%a:%u:%g:%i' "$c/opt/rest-server/data/.htpasswd")" "$(cat "$c/account-metadata")" "$app/$variant account mode/owner/inode preserved"
  check "$(stat -c %s "$c/auth-events")" 0 "$app/$variant no account provisioning on update/retry"
}

restic_auth_collision_assert() {
  local kind=$1 destination
  if [[ "$kind" == creds ]]; then destination="$c/root/rest-server.creds"; else destination="$c/opt/rest-server/data/.htpasswd"; fi
  if [[ -L "$c/collision-before" ]]; then
    check "$(readlink "$destination")" "$(readlink "$c/collision-before")" "$app/$variant existing link preserved"
    if [[ -f "$c/collision-target-before" ]]; then
      check "$(cmp -s "$c/collision-target-before" "$c/collision-target" && printf same || printf changed)" same "$app/$variant link target untouched"
    else
      check "$(test -e "$c/absent-target" && printf present || printf absent)" absent "$app/$variant dangling target not created"
    fi
  else
    check "$(cmp -s "$destination" "$c/collision-before" && printf same || printf changed)" same "$app/$variant competing account bytes retained"
  fi
  if [[ -f "$c/collision-metadata" ]]; then
    check "$(stat -c '%a:%u:%g:%i' "$destination")" "$(cat "$c/collision-metadata")" "$app/$variant collision metadata unchanged"
  else
    check "$(stat -c %a "$destination")" 640 "$app/$variant racing writer mode unchanged"
  fi
}

restic_auth_failure_assert() {
  local credentials=absent account=absent events='' tail
  release_executable_state_assert
  check "$(cmp -s "$c/payload/$release_tag/$release_arch/executable" "$c/opt/rest-server/rest-server" && printf same || printf changed)" same "$app/$variant binary publication precedes auth failure"
  check "$(stat -c %s "$c/services")" 0 "$app/$variant auth failure prevents service start"
  check "$(test -e "$c/etc/systemd/system/rest-server.service" && printf present || printf absent)" absent "$app/$variant auth failure precedes unit creation"
  case "$release_scenario" in
    auth-entropy | auth-entropy-malformed) events=entropy ;;
    auth-hash) events=$'entropy\nhash' ;;
    auth-hash-mismatch | auth-verify) events=$'entropy\nhash\nverify' ;;
    auth-publish-creds | auth-race-creds) events=$'entropy\nhash\nverify\npublish-creds' ;;
    auth-publish-account | auth-race-account)
      events=$'entropy\nhash\nverify\npublish-creds\npublish-account'
      credentials=present
      ;;
  esac
  case "$release_scenario" in
    auth-existing-*)
      tail=${release_scenario#auth-existing-}
      restic_auth_collision_assert "${tail%%-*}"
      if [[ "$tail" == creds-* ]]; then credentials=present; else account=present; fi
      check "$(grep -c 'credentials already exist' "$c/output" || true)" 1 "$app/$variant explicit collision diagnostic"
      ;;
    auth-race-*)
      restic_auth_collision_assert "${release_scenario#auth-race-}"
      if [[ "$release_scenario" == auth-race-creds ]]; then credentials=present; else account=present; fi
      ;;
  esac
  check "$(cat "$c/auth-events")" "$events" "$app/$variant failed stage prevents subsequent effects"
  check "$({ test -e "$c/root/rest-server.creds" || test -L "$c/root/rest-server.creds"; } && printf present || printf absent)" "$credentials" "$app/$variant credential publication state"
  check "$({ test -e "$c/opt/rest-server/data/.htpasswd" || test -L "$c/opt/rest-server/data/.htpasswd"; } && printf present || printf absent)" "$account" "$app/$variant account publication state"
  if [[ "$release_scenario" == auth-publish-account || "$release_scenario" == auth-race-account ]]; then
    restic_auth_private_assert credentials
    check "$(grep -c 'recovery credentials retained at' "$c/output" || true)" 1 "$app/$variant recovery file explicitly reported"
    cp -p "$c/root/rest-server.creds" "$c/recovery-before"
    # A new cold fresh attempt regenerates its self-deleting install bundle, but
    # cannot silently replace the recoverable credential or publish a new account.
    rm -- "$c/generated"
    local fresh_retry=0
    runtime_hooks_invoke install none "$c/fresh-retry-output" "$c/fresh-retry.log" "$c/fresh-retry-errors.log" || fresh_retry=$?
    check "$fresh_retry" 65 "$app/$variant fresh retry refuses retained credential"
    check "$(cmp -s "$c/root/rest-server.creds" "$c/recovery-before" && printf same || printf changed)" same "$app/$variant recovery bytes retained on retry"
    check "$({ test -e "$c/opt/rest-server/data/.htpasswd" || test -L "$c/opt/rest-server/data/.htpasswd"; } && printf present || printf absent)" "$account" "$app/$variant fresh retry preserves account state"
    if [[ "$release_scenario" == auth-race-account ]]; then restic_auth_collision_assert account; fi
    check "$(stat -c %s "$c/services")" 0 "$app/$variant fresh retry cannot start service"
  fi
}

runtime_hooks_assert() {
  if [[ "$release_scenario" == auth-* && "$expected" != 0 ]]; then
    restic_auth_failure_assert
  else
    restic_base_runtime_hooks_assert
    if [[ "$role" == install && "$expected" != 0 ]]; then
      check "$(stat -c %s "$c/auth-events")" 0 "$app/$variant failed executable publication precedes credentials"
      check "$(test -e "$c/root/rest-server.creds" && printf present || printf absent)" absent "$app/$variant failed representation has no credential file"
      check "$(test -e "$c/opt/rest-server/data/.htpasswd" && printf present || printf absent)" absent "$app/$variant archive account default never published"
    fi
  fi
  if [[ "$role" == update ]]; then restic_auth_update_assert; fi
  restic_auth_private_assert privacy
}

runtime_hooks_retry_assert() {
  restic_base_runtime_hooks_retry_assert
  restic_auth_update_assert
  restic_auth_private_assert privacy
}

release_executable_variants
for scenario in entropy entropy-malformed hash hash-mismatch verify publish-creds publish-account race-creds race-account trace; do
  variants+=("amd64:install:auth-$scenario")
done
for kind in creds account; do
  for shape in file empty symlink dangling; do
    variants+=("amd64:install:auth-existing-$kind-$shape")
  done
done
runtime_hooks_main "$@"
