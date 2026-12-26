# shellcheck shell=bash
# Whisparr: store a tag through the API and read it back. It updates itself, so the
# update command only says so.
# shellcheck disable=SC2034  # read by run.sh
UNITS=(whisparr) NO_UPDATE_MESSAGE='offers a built-in updater'

app_serves() {
  fetch /ping | jq -e '.status == "OK"'
}

# api <path> [curl options], with the key the app made for itself
api() {
  local path=$1 key
  shift
  key=$(guest sed -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p' /var/lib/whisparr/config.xml)
  fetch "/api/v3/$path" -H "X-Api-Key: $key" "$@"
}

app_create() {
  api tag -H 'Content-Type: application/json' --data '{"label":"install-test"}' > /dev/null
}

app_kept() {
  api tag | jq -e 'any(.label == "install-test")' > /dev/null
}
