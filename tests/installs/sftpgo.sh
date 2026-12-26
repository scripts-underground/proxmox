# shellcheck shell=bash
# SFTPGo: the web interface answers and what is in the data folder stays.
# shellcheck disable=SC2034  # read by run.sh
UNITS=(sftpgo) NO_UPDATE_MESSAGE='Updated successfully'
KEPT=/srv/sftpgo/install-test.txt

app_serves() {
  [[ "$(fetch /healthz)" == ok ]] && fetch /web/admin > /dev/null
}

app_create() {
  # shellcheck disable=SC2016  # expanded by the container's shell
  guest sh -c 'printf kept > "$1" && chown sftpgo: "$1"' _ "$KEPT"
}

app_kept() {
  [[ "$(guest cat "$KEPT")" == kept ]]
}
