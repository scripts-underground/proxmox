# shellcheck shell=bash
# Shiori: store a bookmark and read it back.
# shellcheck disable=SC2034  # read by run.sh
UNITS=(shiori)

app_serves() {
  fetch /system/liveness
}

# api <path> [curl options], as the first account
api() {
  local path=$1 token
  shift
  token=$(fetch /api/v1/auth/login -H 'Content-Type: application/json' \
    -H 'X-Shiori-Response-Format: new' --data '{"username":"shiori","password":"gopher"}' | jq -er .token)
  # Without the second header every answer is wrapped for old clients.
  fetch "$path" -H "Authorization: Bearer $token" -H 'X-Shiori-Response-Format: new' "$@"
}

app_create() {
  api /api/bookmarks -H 'Content-Type: application/json' \
    --data '{"url":"https://example.com/","title":"install-test","createArchive":false,"tags":[]}' > /dev/null
}

app_kept() {
  api /api/bookmarks | jq -e 'any(.bookmarks[]; .title == "install-test")' > /dev/null
}
