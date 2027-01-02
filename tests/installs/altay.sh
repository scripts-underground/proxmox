# shellcheck shell=bash
# Native Altay Home: setup, trusted TLS, DAV, service-context updates and restore.
# shellcheck disable=SC2034  # read by run.sh
UNITS=(altay)
# Altay still checks releases. Preserve the ordinary no-update probe, but skip
# run.sh's automatic force/start sequence: app_last owns manual maintenance.
NO_UPDATE_MESSAGE='No update available'
ALTAY_TEST_STATE=/var/lib/altay-install-test
# This app's runner scratch stays on disk too, before run.sh allocates any stage.
export TMPDIR=/var/cache/altay-install-test/tmp
mkdir -p "$TMPDIR"

altay_probe() {
  python3 -B "$ROOT/tests/installs/altay.py" "$1" "$BASE" "$ALTAY_TEST_STATE" "$CTID"
}

app_serves() {
  fetch /health | grep -qx ok
}

app_create() {
  altay_probe create || return $?
  BASE=http://$(guest_address):8097
}

app_kept() {
  altay_probe kept
}

app_last() {
  altay_probe maintenance || return $?
  # Reuse the runner's real shutdown/start owner after this app-owned update.
  restart_container || return $?
  altay_probe rebooted || return $?
  altay_probe final
}
