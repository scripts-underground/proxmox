# shellcheck shell=bash
# Configarr: a run by its own service reads the configuration and finishes, and a
# folder of the user's own stays.
# shellcheck disable=SC2034  # read by run.sh
UNITS=() NO_ADDRESS=1

app_serves() {
  # Without a configuration it only says who it is.
  guest systemctl is-active --quiet configarr-task.timer &&
    { guest sh -c 'cd /opt/configarr && ./configarr' || true; } | grep -q 'Configarr Version'
}

app_create() {
  guest sh -c 'mkdir /opt/configarr/templates && printf kept > /opt/configarr/templates/own.yml &&
    printf "sonarr: {}\nradarr: {}\n" > /opt/configarr/config.yml'
}

app_kept() {
  [[ "$(guest cat /opt/configarr/templates/own.yml)" == kept ]] &&
    guest systemctl start --wait configarr-task.service
}

app_interrupted() {
  guest sh -c 'mkdir -p /opt/configarr.backup/files/opt/configarr &&
    mv /opt/configarr/config.yml /opt/configarr/.env /opt/configarr.backup/files/opt/configarr/'
}
