# shellcheck shell=bash
# Scrutiny: register a disk as the collector does and find it on the dashboard.
# shellcheck disable=SC2034  # read by run.sh
UNITS=(influxdb scrutiny)
DISK_SERIAL=INSTALL-TEST-1

# The health answer covers InfluxDB and the SQLite database.
app_serves() {
  local page
  page=$(fetch /) && [[ "${page,,}" == *scrutiny* ]] &&
    fetch /api/health | jq -e '.success == true'
}

app_create() {
  fetch /api/devices/register -H 'Content-Type: application/json' -d '{"data": [{
    "scrutiny_uuid": "6f1c2d3e-4a5b-5c6d-8e7f-0123456789ab", "wwn": "0x5000c500a1b2c3d4",
    "device_name": "sda", "model_name": "Install Test Disk", "serial_number": "'"$DISK_SERIAL"'",
    "device_protocol": "ATA", "device_type": "sat", "capacity": 1000204886016}]}' |
    jq -e '.success == true' > /dev/null
}

# The dashboard's own request. It queries InfluxDB with the generated token.
app_kept() {
  fetch /api/summary |
    jq -e --arg serial "$DISK_SERIAL" 'any(.data.summary[]; .device.serial_number == $serial)' > /dev/null
}
