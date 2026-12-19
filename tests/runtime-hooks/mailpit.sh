#!/usr/bin/env bash
# Models: external metadata, archives, package/account changes, manager/proc
# observations, app protocol outcomes and a failed final rename. Cold hooks
# run the real release, activation and pending helpers.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/addon-release.sh"

app=mailpit
script_type=lxc
release_mode=prebuild
variants=(fresh fresh-arm64 fresh-custom-postfix fresh-postfix-failure selected no-update checker download publication force missing legacy-failed late-failure smtp-failure ancillary-failure stale-generation probe-error emitter-failure emitter-partial emitter-syntax)
hook_paths=(/var/lib/mailpit mailpit-state)

runtime_hooks_variant() {
  case "$variant" in
    fresh-arm64 | fresh-custom-postfix) role=install ;;
    fresh-postfix-failure) role=install fault=postfix ;;
    checker) fault=checker ;;
    publication) fault=publication ;;
    legacy-failed | late-failure | smtp-failure | ancillary-failure | stale-generation | probe-error | emitter-*) fault=$variant ;;
  esac
}

runtime_hooks_expected() {
  case "$variant" in
    checker) expected=17 ;;
    missing) expected=1 ;;
    fresh-postfix-failure) expected=53 ;;
    publication) expected=54 ;;
    late-failure | smtp-failure | ancillary-failure | stale-generation) expected=124 ;;
    probe-error | emitter-partial) expected=65 ;;
    emitter-failure) expected=63 ;;
    emitter-syntax) expected=1 ;;
  esac
}

runtime_hooks_model() {
  addon_release_model
  local arch
  arch=$(cat "$c/architecture")
  release_asset="mailpit-linux-${arch}.tar.gz"
  # A cold pending retry is a new release-selection transaction.
  if [[ "$APP_FAULT" == none && -s "$c/failed-download" ]]; then
    mv "$c/requests" "$c/failed-requests"
    : > "$c/requests"
  fi
  dpkg() {
    if [[ "$*" == --print-architecture ]]; then
      cat "$c/architecture"
    else
      command dpkg "$@"
    fi
  }
  dpkg-query() {
    if [[ "${!#}" == postfix ]]; then
      [[ -f "$c/postfix-interfaces" ]] || return 1
      printf 'installed'
    else
      command dpkg-query "$@"
    fi
  }
  apt-mark() { printf 'openssl\npython3\n'; }
  case "$APP_FAULT" in
    emitter-failure)
      svc_activation_probe_contents() {
        printf 'import os\n'
        return 63
      }
      ;;
    emitter-partial)
      svc_activation_probe_contents() { printf 'import os\n'; }
      ;;
    emitter-syntax)
      svc_activation_probe_contents() { printf 'def invalid (\n# End svc_activation_probe_contents\n'; }
      ;;
  esac
  postconf() { cat "$c/postfix-interfaces"; }
  curl_download() {
    printf 'download\n' >> "$c/order"
    if [[ "$APP_FAULT" == download ]]; then
      printf '%s\n' "$2" > "$c/failed-download"
      return 22
    fi
    addon_release_download "$@"
  }
  mv() {
    if [[ "$APP_FAULT" == publication && "$#" == 4 && "$3" == /opt/mailpit/.gh-binary.*/new && "$4" == /opt/mailpit/mailpit ]]; then
      printf '%s\n' "$4" > "$c/failed-publication"
      return 54
    fi
    command mv "$@"
  }
  systemctl() {
    printf '%s\n' "$1" >> "$c/order"
    if [[ "${!#}" == postfix.service ]]; then
      printf '%s\n' "$*" >> "$c/postfix-actions"
      [[ "$APP_FAULT" != postfix ]] || return 53
    else
      # Record Mailpit's own launch separately from dependent services. On
      # late failure the manager acknowledged it even though readiness failed.
      printf '%s\n' "$*" >> "$c/mailpit-controls"
      printf 'active\n' > "$c/service-state"
      stat -c '%d:%i' /opt/mailpit/mailpit > "$c/service-inode"
      printf '1\n' > "$c/generation"
      if [[ "$APP_FAULT" == late-failure ]]; then
        printf 'failed\n' > "$c/service-state"
      fi
      if [[ "$1" == restart ]]; then
        printf '%s %s\n' "$(/opt/mailpit/mailpit)" "$(< "$HOME/.mailpit")" >> "$c/restart-release"
      fi
    fi
  }
  timeout() {
    if [[ "$1" == -k1s ]]; then
      case "$3" in
        systemctl)
          local state generation
          state=$(< "$c/service-state")
          generation=$(< "$c/generation")
          if [[ "$state" == active ]]; then
            printf 'ActiveState=active\nSubState=running\nMainPID=100\n'
          else
            printf 'ActiveState=failed\nSubState=failed\nMainPID=0\n'
          fi
          # Zero is the fixture's initial observation counter, not a valid
          # systemd invocation identifier for its running service.
          printf 'LoadState=loaded\nInvocationID=%032x\n' "$((generation + 1))"
          return 0
          ;;
        stat)
          if [[ "${!#}" == /proc/100/exe ]]; then
            cat "$c/service-inode"
            return
          fi
          ;;
        cat)
          printf '100 (mailpit) S 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 500 0\n'
          return 0
          ;;
        /usr/bin/python3)
          [[ "$APP_FAULT" != probe-error ]] || return 65
          if [[ "$APP_FAULT" == tls-trust-error ]]; then
            printf 'Mailpit activation: cannot verify local process or TLS configuration\n' >&2
            return 65
          fi
          local generation
          generation=$(< "$c/generation")
          printf '%s\n' "$generation" >> "$c/http-checked"
          if [[ "$APP_FAULT" == smtp-failure && "$generation" != 0 ]]; then return 1; fi
          printf '%s\n' "$generation" >> "$c/smtp-checked"
          if [[ "$APP_FAULT" == ancillary-failure && "$generation" != 0 ]]; then return 1; fi
          if [[ "$APP_FAULT" == stale-generation && "$generation" != 0 ]]; then
            printf '%s\n' "$((generation + 1))" > "$c/generation"
          fi
          printf 'Mailpit HTTP/DB and SMTP verified\n'
          return 0
          ;;
      esac
    fi
    command timeout "$@"
  }
  sleep() {
    if [[ "$*" == 1 && "$APP_FAULT" =~ ^(late-failure|smtp-failure|ancillary-failure|stale-generation)$ ]]; then
      SECONDS=$((SECONDS + 121))
    else
      command sleep "$@"
    fi
  }
  id() {
    if [[ "$*" == '-u mailpit' ]]; then
      [[ -s "$c/account" ]] || return 1
      printf '105\n'
    else
      command id "$@"
    fi
  }
  useradd() { printf '%s\n' "$*" > "$c/account"; }
  install() {
    if [[ "$*" == *'-o mailpit -g mailpit'* ]]; then
      printf '%s\n' "$*" > "$c/state-install"
      command install -d -m 0750 "$c/mailpit-state" "$c/mailpit-state/tmp"
    else
      command install "$@"
    fi
  }
}

runtime_hooks_setup() {
  local arch=amd64
  [[ "$variant" != fresh-arm64 ]] || arch=arm64
  printf '%s\n' "$arch" > "$c/architecture"
  : > "$c/requests"
  : > "$c/downloads"
  : > "$c/failed-download"
  : > "$c/order"
  : > "$c/postfix-actions"
  : > "$c/restart-release"
  : > "$c/mailpit-controls"
  : > "$c/http-checked"
  : > "$c/smtp-checked"
  printf '0\n' > "$c/generation"
  printf 'active\n' > "$c/service-state"
  case "$variant" in
    fresh | fresh-postfix-failure) printf 'loopback-only\n' > "$c/postfix-interfaces" ;;
    fresh-custom-postfix) printf 'all\n' > "$c/postfix-interfaces" ;;
  esac
  printf '#!/bin/sh\nprintf "new-mailpit\\n"\n' > "$c/payload/mailpit"
  chmod 0755 "$c/payload/mailpit"
  [[ "$role" == update ]] || return 0

  mkdir -p "$c/etc/mailpit" "$c/mailpit-state/tmp" "$c/etc/systemd/system/mailpit.service.d"
  printf 'MP_UI_BIND_ADDR=0.0.0.0:8080\nMP_SMTP_BIND_ADDR=0.0.0.0:2525\nMP_LABEL="Operator inbox"\n' > "$c/etc/mailpit/mailpit.env"
  printf 'existing-unit\n' > "$c/etc/systemd/system/mailpit.service"
  printf '[Service]\nEnvironment=OPERATOR_SETTING=kept\n' > "$c/etc/systemd/system/mailpit.service.d/operator.conf"
  printf 'existing database\n' > "$c/mailpit-state/mailpit.db"
  chmod 0600 "$c/etc/mailpit/mailpit.env" "$c/etc/systemd/system/mailpit.service.d/operator.conf" "$c/mailpit-state/mailpit.db"
  printf '#!/bin/sh\nprintf "old-mailpit\\n"\n' > "$c/opt/mailpit/mailpit"
  chmod 0755 "$c/opt/mailpit/mailpit"
  stat -c '%u:%g:%a:%i' "$c/opt/mailpit/mailpit" > "$c/old-executable"
  stat -c '%d:%i' "$c/opt/mailpit/mailpit" > "$c/service-inode"
  mailpit_saved_state > "$c/saved-state"
  case "$variant" in
    no-update | force | legacy-failed) printf '2.0.0\n' > "$c/home/.mailpit" ;;
    *) printf '1.0.0\n' > "$c/home/.mailpit" ;;
  esac
  if [[ "$variant" == force ]]; then printf 'interrupted same-version update\n' > "$c/state/mailpit"; fi
  if [[ "$variant" == legacy-failed ]]; then printf 'failed\n' > "$c/service-state"; fi
  if [[ "$variant" == missing ]]; then mv "$c/opt/mailpit" "$c/absent-mailpit"; fi
  if [[ "$variant" == emitter-* ]]; then
    mkdir -p "$c/local/lib"
    printf '# saved helper\n' > "$c/local/lib/mailpit-activation.sh"
    printf '# saved checker\n' > "$c/local/lib/mailpit-activation.py"
    mailpit_checker_files > "$c/checker-files-before"
  fi
}

mailpit_checker_files() {
  local file
  for file in "$c/local/lib/mailpit-activation."{py,sh}; do
    stat -c '%u:%g:%a:%i' "$file"
    sha256sum "$file"
  done
}

mailpit_saved_state() {
  local path
  for path in "$c/etc/mailpit/mailpit.env" "$c/etc/systemd/system/mailpit.service" \
    "$c/etc/systemd/system/mailpit.service.d/operator.conf" "$c/mailpit-state/mailpit.db"; do
    stat -c '%a %u:%g %i' "$path"
    sha256sum "$path"
  done
}

mailpit_assert_install() {
  local config=$c/etc/mailpit/mailpit.env unit=$c/etc/systemd/system/mailpit.service property
  check "$(cat "$c/account")" "--system --user-group --home-dir $c/mailpit-state --shell /usr/sbin/nologin mailpit" 'Mailpit creates its system account'
  check "$(cat "$c/state-install")" "-d -m 0750 -o mailpit -g mailpit $c/mailpit-state $c/mailpit-state/tmp" 'Mailpit gives its account writable state and scratch'
  check "$(stat -c '%u:%g %a' "$config")" '0:0 640' 'Mailpit fresh environment file has root ownership and private mode'
  for property in "MP_DATABASE=$c/mailpit-state/mailpit.db" MP_UI_BIND_ADDR=0.0.0.0:80 \
    MP_SMTP_BIND_ADDR=0.0.0.0:25 MP_DISABLE_VERSION_CHECK=true; do
    check "$(grep -Fx "$property" "$config" || true)" "$property" "Mailpit sets $property"
  done
  for property in User=mailpit Group=mailpit "WorkingDirectory=$c/mailpit-state" \
    "Environment=TMPDIR=$c/mailpit-state/tmp" "EnvironmentFile=$config" ExecStart=/opt/mailpit/mailpit \
    AmbientCapabilities=CAP_NET_BIND_SERVICE CapabilityBoundingSet=CAP_NET_BIND_SERVICE; do
    check "$(grep -Fx "$property" "$unit" || true)" "$property" "Mailpit unit sets $property"
  done
  case "$variant" in
    fresh)
      check "$(cat "$c/postfix-actions")" 'disable --now postfix.service' 'Mailpit takes over SMTP from stock Postfix'
      check "$(cat "$c/order")" $'download\ndisable\nenable' 'Mailpit starts only after release download and SMTP handoff'
      check "$(cat "$c/mailpit-controls")" 'enable -q --now mailpit' 'Mailpit enables and starts after install'
      ;;
    fresh-postfix-failure)
      check "$(cat "$c/order")" $'download\ndisable' 'Mailpit does not attempt to start after a failed SMTP handoff'
      check "$(cat "$c/mailpit-controls")" '' 'Mailpit leaves its service stopped after SMTP handoff failure'
      ;;
    *)
      check "$(cat "$c/postfix-actions")" '' 'Mailpit does not change absent or custom Postfix'
      check "$(cat "$c/order")" $'download\nenable' 'Mailpit starts only after release download'
      ;;
  esac
}

mailpit_assert_deployed() {
  check "$("$c/opt/mailpit/mailpit")" new-mailpit "Mailpit $variant publishes the executable"
  check "$(cat "$c/downloads")" "https://fixture.invalid/v2.0.0/mailpit-linux-$(cat "$c/architecture").tar.gz" "Mailpit $variant deploys the expected tag and architecture"
  check "$(cat "$c/home/.mailpit")" 2.0.0 "Mailpit $variant advances its release marker"
}

mailpit_assert_unpublished() {
  check "$(cat "$c/mailpit-controls")" '' "Mailpit $variant failure leaves the service untouched"
  check "$("$c/opt/mailpit/mailpit")" old-mailpit "Mailpit $variant failure preserves the previous binary"
  check "$(stat -c '%u:%g:%a:%i' "$c/opt/mailpit/mailpit")" "$(cat "$c/old-executable")" "Mailpit $variant failure retains the executable inode and permissions"
  check "$(cat "$c/home/.mailpit")" 1.0.0 "Mailpit $variant failure does not advance the marker"
}

mailpit_assert_restart() {
  check "$(cat "$c/mailpit-controls")" 'restart mailpit' "Mailpit $variant only restarts the service"
  check "$(cat "$c/restart-release")" 'new-mailpit 2.0.0' "Mailpit $variant restart sees the published executable and marker"
}

runtime_hooks_assert() {
  if [[ "$role" == install ]]; then
    mailpit_assert_install
    mailpit_assert_deployed
    if [[ "$variant" != fresh-postfix-failure ]]; then
      check "$(cat "$c/smtp-checked")" 1 "Mailpit $variant checks the started generation"
    fi
    return
  fi
  check "$(mailpit_saved_state)" "$(cat "$c/saved-state")" "Mailpit $variant retains configuration, data, unit and drop-in metadata"
  check "$(cat "$c/postfix-actions")" '' "Mailpit $variant does not modify Postfix on update"
  case "$variant" in
    checker | no-update | missing | probe-error)
      check "$(cat "$c/downloads")" '' "Mailpit $variant does not download code"
      check "$(cat "$c/mailpit-controls")" '' "Mailpit $variant does not touch services"
      if [[ "$variant" == no-update ]]; then
        check "$(cat "$c/smtp-checked")" $'0\n0' 'Mailpit no-op checks the same generation on both sides of selection'
      fi
      ;;
    emitter-*)
      mailpit_assert_unpublished
      check "$(cat "$c/downloads")" '' "Mailpit $variant does not download"
      check "$(mailpit_checker_files)" "$(cat "$c/checker-files-before")" "Mailpit $variant retains helper/checker bytes, identities and modes"
      check "$(find "$c/local/lib" -type f | wc -l)" 2 "Mailpit $variant leaves no publication stage"
      ;;
    download)
      mailpit_assert_unpublished
      check "$(cat "$c/failed-download")" 'https://fixture.invalid/v2.0.0/mailpit-linux-amd64.tar.gz' 'Mailpit download failure used the checked raw tag'
      ;;
    publication)
      mailpit_assert_unpublished
      check "$(cat "$c/failed-publication")" '/opt/mailpit/mailpit' 'Mailpit reaches the final publication rename'
      ;;
    selected | force | legacy-failed)
      mailpit_assert_deployed
      mailpit_assert_restart
      check "$(cat "$c/order")" $'download\nrestart' "Mailpit $variant only affects the service after deployment"
      check "$(grep -c '/releases/latest$' "$c/requests" || true)" 1 "Mailpit $variant resolves latest once"
      check "$(grep -c '/releases/tags/v2.0.0$' "$c/requests" || true)" 1 "Mailpit $variant requests the checked raw tag"
      ;;
    late-failure | smtp-failure | ancillary-failure | stale-generation)
      mailpit_assert_deployed
      mailpit_assert_restart
      check "$(grep -cE 'Updated Mailpit|HTTP/DB and SMTP verified' "$c/output" || true)" 0 "Mailpit $variant cannot emit activation success"
      case "$variant" in
        late-failure) check "$(cat "$c/service-state")" failed 'Manager acknowledged a later failed app' ;;
        smtp-failure)
          check "$(cat "$c/http-checked")" $'0\n1' 'Mailpit replacement answered HTTP'
          check "$(cat "$c/smtp-checked")" 0 'Mailpit replacement did not pass SMTP'
          ;;
        ancillary-failure)
          check "$(cat "$c/http-checked")" $'0\n1' 'Mailpit replacement answered HTTP before the configured ancillary role failed'
          check "$(cat "$c/smtp-checked")" $'0\n1' 'Mailpit replacement answered SMTP before the configured ancillary role failed'
          ;;
        stale-generation)
          check "$(cat "$c/smtp-checked")" $'0\n1' 'Mailpit replacement answered HTTP and SMTP'
          check "$(cat "$c/generation")" 2 'Mailpit replaced the answering generation during the check'
          ;;
      esac
      sha256sum "$c/local/sbin/update" > "$c/frozen-before-retry"
      ;;
  esac
}

runtime_hooks_retry_needed() { [[ "$variant" == download || "$variant" == late-failure ]]; }
runtime_hooks_retry_assert() {
  if [[ "$variant" == late-failure ]]; then
    check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/frozen-before-retry")" 'Mailpit retries the same frozen update command'
    check "$(cat "$c/mailpit-controls")" $'restart mailpit\nrestart mailpit' 'Mailpit retries activation once'
    check "$(cat "$c/smtp-checked")" $'0\n1' 'Mailpit retry verified replacement SMTP'
    check "$(cat "$c/order")" $'download\nrestart\ndownload\nrestart' 'Mailpit retries the selected release without a pre-download stop'
    check "$(mailpit_saved_state)" "$(cat "$c/saved-state")" 'Mailpit activation retry retains all operator state'
    return
  fi
  mailpit_assert_deployed
  mailpit_assert_restart
  check "$(mailpit_saved_state)" "$(cat "$c/saved-state")" 'Mailpit retry retains all operator state'
  check "$(cat "$c/order")" $'download\ndownload\nrestart' 'Mailpit retry restarts only after successful deployment'
}

mailpit_adoption_produce() (
  local CASE_ROOT=$c
  curl() {
    # Source only: initialization is exercised by the real cold commands and
    # the native CT. This probe uses file:// for the actual library fetches.
    [[ "$*" != */misc/bootstrap/lxc ]] || return 0
    command curl "$@"
  }
  # shellcheck source=/dev/null
  source "$ROOT/scripts/lxc/mailpit.sh" || return "$?"
  # shellcheck source=/dev/null
  source "$c/bundle.func" || return "$?"
  # shellcheck source=/dev/null
  source "$c/repo/misc/core.func" || return "$?"
  APP=Mailpit NSAPP=mailpit REPO_BASE="file://$c/repo"
  LXC_REQUIRED_CPU=1 LXC_REQUIRED_RAM=512
  var_lxc_tmpdir="$c/scratch"
  mailpit_publish_source_updater
)

mailpit_lifetime_worker() {
  cat << 'PYTHON'
import os
from pathlib import Path
import runpy
import signal
import stat
import sys


def record(event):
    with Path("/case/lifetime-events").open("a") as events:
        print(event, file=events)


def observe_term(signum, _frame):
    record("TERM")
    if mode == "term":
        signal.signal(signum, signal.SIG_DFL)
        os.kill(os.getpid(), signum)


mode = sys.argv[1]
checker = runpy.run_path("/usr/local/lib/mailpit-activation.py")
process = checker["Process"].__new__(checker["Process"])
process.proc = Path("/proc/self")
process.cwd = "/"
process.env = {"SSL_CERT_FILE": "", "SSL_CERT_DIR": "/case/lifetime-trust"}
signal.signal(signal.SIGTERM, observe_term)
with checker["public_trust_view"](process) as trust:
    root = Path(os.environ["TMPDIR"])
    view = Path(trust.directories[0])
    link, = view.iterdir()
    assert view.parent == root and link.is_symlink() and link.is_file()
    receipt = (root, view, link, os.getpid(), oct(stat.S_IMODE(root.stat().st_mode)))
    Path("/case/lifetime-receipt").write_text("".join(f"{item}\n" for item in receipt))
    record("view-created")
    if mode not in ("error", "cleanup72"):
        print("fixture verdict", flush=True)
    if mode in ("term", "kill"):
        while True:
            signal.pause()
sys.exit(65 if mode in ("error", "cleanup72") else 0)
PYTHON
}

runtime_hooks_more_cases() {
  c="$work/mailpit-source-adoption"
  mkdir -p "$c/"{bin,sbin,scratch,repo/misc}
  local inventory lib status=0
  inventory=$(bash -c 'source "$1/misc/bundle.func"; _framework_library_inventory lxc' bash "$ROOT") || return "$?"
  while read -r lib _; do
    cp "$ROOT/misc/$lib" "$c/repo/misc/"
  done <<< "$inventory"
  sed -i -e 's|/var/lib/scripts-underground/maintenance-locks|${CASE_ROOT}/locks|g' \
    -e "s|_am_dir=''|_am_dir=\$CASE_ROOT|" \
    -e 's|_am_remaining=${_am_root#/}|_am_remaining=${_am_root#"$CASE_ROOT"/}|' "$c/repo/misc/core.func"
  sed -e 's|/usr/local/sbin/update|${CASE_ROOT}/sbin/update|g' \
    -e 's|/usr/bin/update|${CASE_ROOT}/bin/update|g' "$ROOT/misc/bundle.func" > "$c/bundle.func"
  printf '#!/usr/bin/env bash\nexit 11\n' > "$c/sbin/update"
  chmod 0700 "$c/sbin/update"
  ln -s "$c/sbin/update" "$c/bin/update"
  mailpit_adoption_produce > "$c/adoption.log" 2>&1 || status=$?
  check "$status" 0 'Mailpit current source invokes the guarded frozen publisher'
  check "$(readlink "$c/bin/update")" "$c/sbin/update" 'Mailpit source leaves the update alias intact'
  check "$(stat -c '%u:%g %a' "$c/sbin/update")" '0:0 700' 'Mailpit source publishes a root-owned updater'
  check "$(grep -Fx 'declare -- LXC_SCRIPT_ID=mailpit' "$c/sbin/update" || true)" 'declare -- LXC_SCRIPT_ID=mailpit' 'Mailpit source bakes literal identity'
  check "$(grep -Fx 'declare -- LXC_REQUIRED_CPU=1' "$c/sbin/update" || true)" 'declare -- LXC_REQUIRED_CPU=1' 'Mailpit source bakes CPU requirement'
  check "$(grep -Fx 'declare -- LXC_REQUIRED_RAM=512' "$c/sbin/update" || true)" 'declare -- LXC_REQUIRED_RAM=512' 'Mailpit source bakes RAM requirement'
  check "$(grep -c '^declare .*var_lxc_mailpit_recipe=' "$c/sbin/update" || true)" 1 'Mailpit source bakes exactly one activation recipe'
  check "$(grep -c '^mailpit_publish_source_updater[[:space:]]*()' "$c/sbin/update" || true)" 0 'Mailpit frozen command does not define its source-only hook'
  check "$(grep -c '^load_lxc_update_helpers[[:space:]]*()' "$c/sbin/update" || true)" 0 'Mailpit frozen command does not import current helper transport'
  check "$(grep -c '^svc_activation_probe_contents[[:space:]]*()' "$c/sbin/update" || true)" 1 'Mailpit frozen command embeds its own activation emitter'
  check "$(grep -Fx 'run_update_script "$@"' "$c/sbin/update" || true)" 'run_update_script "$@"' 'Mailpit source publishes the ordinary cold runner'
  if [[ "$status" != 0 ]]; then tail -12 "$c/adoption.log" >&2; fi
  bash "$ROOT/tests/mailpit-source-update.test.sh" || failures=$((failures + 1))
}

runtime_hooks_main "$@"
