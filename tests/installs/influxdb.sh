# shellcheck shell=bash
# InfluxDB: set it up, store a value and read it back.
# shellcheck disable=SC2034  # read by run.sh
UNITS=(influxdb) NO_UPDATE_MESSAGE='Updated successfully'
TOKEN=install-test-token

app_serves() {
  fetch /health | jq -e '.status == "pass"'
}

app_create() {
  fetch /api/v2/setup -H 'Content-Type: application/json' \
    --data '{"username":"tester","password":"install-test","org":"test","bucket":"kept","token":"install-test-token"}' > /dev/null &&
    fetch '/api/v2/write?org=test&bucket=kept' -H "Authorization: Token $TOKEN" --data-binary 'probe value=42'
}

app_kept() {
  fetch '/api/v2/query?org=test' -H "Authorization: Token $TOKEN" -H 'Content-Type: application/vnd.flux' \
    --data 'from(bucket: "kept") |> range(start: -1d) |> filter(fn: (r) => r._measurement == "probe")' | grep -q ',42,value,probe'
}
