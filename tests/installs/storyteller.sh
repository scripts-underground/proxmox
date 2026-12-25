# shellcheck shell=bash
# Storyteller: set up the admin account in the first-run form and sign in with it.
# shellcheck disable=SC2034  # read by run.sh
UNITS=(storyteller)
ADMIN_PASSWORD=install-test-1

# The health answer covers the database and the Readium service.
app_serves() {
  local page
  page=$(fetch /) && [[ "$page" == *Storyteller* ]] &&
    fetch /api/health | jq -e '.status == "healthy"' &&
    guest test -s /opt/storyteller/data/storyteller.db
}

# Without JavaScript a browser posts the form with the hidden field that names its
# handler.
app_create() {
  local page
  page=$(fetch /init) || return 1
  if [[ ! "$page" =~ \$ACTION_ID_[0-9a-f]+ ]]; then
    echo 'The first-run page has no setup form' >&2
    return 1
  fi
  curl -fsS --max-time 60 -o /dev/null -H "Origin: $BASE" \
    --form-string "${BASH_REMATCH[0]}=" --form-string email=admin@example.com \
    --form-string 'fullName=Install Test' --form-string username=admin \
    --form-string "password=$ADMIN_PASSWORD" "$BASE/init"
}

app_kept() {
  fetch /api/v2/token --form-string usernameOrEmail=admin --form-string "password=$ADMIN_PASSWORD" |
    jq -e '.access_token | length > 0' > /dev/null
}
