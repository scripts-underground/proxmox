# shellcheck shell=bash
# HedgeDoc: write a note over HTTP and read it back.
# shellcheck disable=SC2034  # read by run.sh
UNITS=(hedgedoc)
NOTE_TEXT=$'# Install test\n\nThis note has to survive updates and restarts.'

app_serves() {
  local page
  page=$(fetch /) && [[ "$page" == *HedgeDoc* ]] &&
    fetch /_health | jq -e '.ready == true'
}

# HedgeDoc answers a new note with a redirect to its address.
app_create() {
  local url
  url=$(curl -fsS --max-time 60 -o /dev/null -w '%{redirect_url}' \
    -H 'Content-Type: text/markdown' --data-binary "$NOTE_TEXT" "$BASE/new") || return 1
  NOTE_PATH=${url#"$BASE"}
  [[ "$NOTE_PATH" == /?* ]]
}

app_kept() {
  [[ "$(fetch "$NOTE_PATH/download")" == "$NOTE_TEXT" ]]
}
