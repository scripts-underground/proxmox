# shellcheck shell=bash
# IronClaw: start a conversation with the login token and find it again. Answers need an
# AI provider, which the test does not have.
# shellcheck disable=SC2034  # read by run.sh
UNITS=(ironclaw)

# api <path> [curl options]
api() {
  local path=$1
  shift
  fetch "/api/webchat/v2/$path" -H "Authorization: Bearer $(guest cat /root/.ironclaw/reborn/webui-token)" "$@"
}

app_serves() {
  fetch / > /dev/null && api threads
}

app_create() {
  THREAD=$(api threads -H 'Content-Type: application/json' --data '{"client_action_id":"install-test"}' |
    jq -er 'first(.. | .thread_id? // empty)')
}

app_kept() {
  api threads | jq -e --arg id "$THREAD" 'any(.. | .thread_id? // empty; . == $id)' > /dev/null
}
