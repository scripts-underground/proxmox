# shellcheck shell=bash
# Mafl: the page shows the title from the user's configuration.
# shellcheck disable=SC2034  # read by run.sh
UNITS=(mafl)

app_serves() {
  fetch /api/settings
}

app_create() {
  guest sh -c 'printf "title: install-test\nservices: []\n" > /opt/mafl/data/config.yml && systemctl restart mafl' &&
    wait_for 'Mafl is back' 300 app_serves
}

app_kept() {
  fetch /api/settings | jq -e '.title == "install-test"' > /dev/null
}

# Two earlier updates left the data two folders too deep.
app_interrupted() {
  guest sh -c 'cd /opt/mafl/data && mkdir -p data/data && mv config.yml data/data/'
}
