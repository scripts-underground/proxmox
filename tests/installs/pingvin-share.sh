# shellcheck shell=bash
# Pingvin Share: register, share a file through the proxy and download it again.
# shellcheck disable=SC2034  # read by run.sh
UNITS=(pingvin-share-backend pingvin-share caddy)
SHARE_ID=install-test
FILE_TEXT='This file has to survive updates and restarts.'

app_serves() {
  local page
  page=$(fetch /) && [[ "$page" == *Pingvin* ]] &&
    fetch /api/configs | jq -e 'any(.[]; .key == "general.appName")'
}

# The same requests the web interface sends.
app_create() {
  local cookies=$EVIDENCE/cookies.txt json='Content-Type: application/json'
  fetch /api/auth/signUp -o /dev/null -c "$cookies" -H "$json" \
    -d '{"email":"admin@example.com","username":"admin","password":"install-test-1"}' || return 1
  fetch /api/shares -o /dev/null -b "$cookies" -H "$json" \
    -d "{\"id\":\"$SHARE_ID\",\"name\":\"Install test\",\"expiration\":\"never\",\"recipients\":[],\"security\":{}}" || return 1
  FILE_ID=$(fetch "/api/shares/$SHARE_ID/files?name=note.txt&chunkIndex=0&totalChunks=1" -b "$cookies" \
    -H 'Content-Type: application/octet-stream' --data-binary "$FILE_TEXT" | jq -er .id) || return 1
  fetch "/api/shares/$SHARE_ID/complete" -o /dev/null -b "$cookies" -X POST
}

app_kept() {
  [[ "$(fetch "/api/shares/$SHARE_ID/files/$FILE_ID")" == "$FILE_TEXT" ]]
}
