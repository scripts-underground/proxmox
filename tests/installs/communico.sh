# shellcheck shell=bash
# Packaged Communico: real setup, Matrix state and Admin backups; also a separate
# v0.1.3-to-current installation, with the earlier unit's permanent port override.
# shellcheck disable=SC2034  # read by run.sh
UNITS=(communico)
COMMUNICO_TEST_STATE=/var/lib/communico-install-test
if [[ -n "${COMMUNICO_INITIAL_RELEASE:-}" ]]; then
  export var_appversion=$COMMUNICO_INITIAL_RELEASE
  NO_UPDATE_MESSAGE='Updated successfully!'
fi

communico_probe() {
  python3 -B "$ROOT/tests/installs/communico.py" "$1" "$BASE" "$COMMUNICO_TEST_STATE" "$CTID"
}

app_serves() {
  local BASE=$BASE
  if [[ -n "${COMMUNICO_INITIAL_RELEASE:-}" ]] && guest test -f /var/lib/communico/config/communico.toml; then
    BASE=http://$(guest_address):8099
  fi
  fetch /api/v1/setup/status | jq -e 'has("setupRequired")'
}

app_create() {
  communico_probe create || return $?
  # The creator's explicit old-release pin must not leak into the update process.
  unset var_appversion
}

app_kept() {
  communico_probe kept
}

app_last() {
  communico_probe final
}
