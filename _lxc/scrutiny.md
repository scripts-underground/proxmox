---
slug: scrutiny
title: Scrutiny
tags: [monitoring, smart]
logo: /assets/logos/scrutiny.webp
by: alexindigo
repo: https://github.com/AnalogJ/scrutiny
site: https://github.com/AnalogJ/scrutiny
port: 80
cpu: 1
ram: 1024
disk: 4
maintainer: alexindigo
---

Scrutiny is a hard drive health dashboard and S.M.A.R.T. monitor. The web UI
shows drive failures, temperature history and attributes.

Install the separate [PVE Scrutiny Collector]({{ '/pve/scrutiny-collector/' | relative_url }})
on the PVE machine that owns the disks, supplying this dashboard's HTTP(S)
endpoint. That component provides the daily collection timer. Creating the
dashboard LXC does not install host software or grant it physical disk access.

Updates replace the web executable and frontend together and keep everything in
`/opt/scrutiny/config`. An install from an older version of this script that has
no configuration, or still the exact file that version wrote, also gets a local
InfluxDB, a new configuration and the current service. Any other configuration is
never changed, so it must point `web.influxdb` at an InfluxDB server you run.

Updates do not set up InfluxDB or write a configuration if you changed
`scrutiny.service` or added a drop-in for it. In that case, install InfluxDB 2.8.0
or newer and configure it yourself in the file your service names after `--config`,
by default `/opt/scrutiny/config/scrutiny.yaml`. `SCRUTINY_...` variables in the service
override that file. Then run `systemctl restart scrutiny`.
