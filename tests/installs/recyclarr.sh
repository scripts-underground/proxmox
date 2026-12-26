# shellcheck shell=bash
# Recyclarr: it lists the templates of the TRaSH Guides, which needs its server program
# and the network, and the user's configuration stays.
# shellcheck disable=SC2034  # read by run.sh
UNITS=(cron) NO_ADDRESS=1
KEPT=/root/.config/recyclarr/recyclarr.yml

app_serves() {
  local output
  output=$(guest recyclarr config list templates --format tsv 2>&1) && [[ "${output,,}" == *radarr* ]] || {
    printf '%s\n' "$output" >&2
    return 1
  }
}

app_create() {
  # shellcheck disable=SC2016  # expanded by the container's shell
  guest sh -c '[ -s "$1" ] && printf "# install-test\n" >> "$1"' _ "$KEPT"
}

app_kept() {
  [[ "$(guest tail -n 1 "$KEPT")" == '# install-test' ]] && guest test -s /etc/cron.d/recyclarr
}
