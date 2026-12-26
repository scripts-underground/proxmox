# shellcheck shell=bash
# Ombi: create the first user as the setup page does, and log in with it.
# shellcheck disable=SC2034  # read by run.sh
UNITS=(ombi)

app_serves() {
  fetch /api/v1/Status
}

app_create() {
  fetch /api/v1/Identity/Wizard -H 'Content-Type: application/json' \
    --data '{"username":"tester","password":"Install-test-1","usePlexAdminAccount":false}' | jq -e '.result == true' > /dev/null
}

app_kept() {
  fetch /api/v1/Token -H 'Content-Type: application/json' \
    --data '{"username":"tester","password":"Install-test-1"}' | jq -e '.access_token | length > 0' > /dev/null
}

app_interrupted() {
  guest sh -c 'systemctl stop ombi && cd /opt/ombi && mv Ombi.db OmbiExternal.db OmbiSettings.db /opt'
}
