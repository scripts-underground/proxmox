# shellcheck shell=bash
# Redis: store a value and read it back. It refuses other machines until the user
# sets a password, so the client runs in the container.
# shellcheck disable=SC2034  # read by run.sh
UNITS=(redis-server) NO_UPDATE_MESSAGE='Updated successfully'

app_serves() {
  [[ "$(guest redis-cli ping)" == PONG ]]
}

app_create() {
  [[ "$(guest redis-cli set install-test kept)" == OK && "$(guest redis-cli save)" == OK ]]
}

app_kept() {
  [[ "$(guest redis-cli get install-test)" == kept ]]
}
