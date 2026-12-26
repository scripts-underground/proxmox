---
slug: scrutiny-collector
title: Scrutiny Collector
tags: [monitoring, smart]
logo: /assets/logos/scrutiny.webp
by: alexindigo
repo: https://github.com/AnalogJ/scrutiny
site: https://github.com/AnalogJ/scrutiny
maintainer: alexindigo
---

Collects local disk S.M.A.R.T. data on the PVE machine and sends it to an
existing [Scrutiny dashboard]({{ '/lxc/scrutiny/' | relative_url }}).
Install this component separately, as root on each PVE machine whose disks
you want to monitor. The dashboard LXC never installs host software for you.

## Configuration and use

On first installation, supply `var_collector_api_endpoint` or answer the
required HTTP(S) endpoint prompt, for example `http://192.0.2.10/`.
A reverse-proxy base path is retained and given a trailing slash.
`var_collector_host_id` optionally sets the host label; otherwise it uses
`hostname -s`. These overrides apply only when creating the native config.

Edit `/opt/scrutiny/config/collector.yaml` afterward. An existing
`collector.yml` is used when `collector.yaml` is absent. Existing native
configuration and file modes are preserved, including device overrides.
Initially the collector uses all detected devices; use upstream `devices`
and `allow_listed_devices` settings to select or override them.

The root oneshot service uses smartmontools and runs once during installation.
`scrutiny-collector.timer` schedules collection daily at 02:00 local time,
with a 30-second randomized delay and persistent missed-run handling.
Use `systemctl start scrutiny-collector.service` for a one-off collection,
`systemctl list-timers scrutiny-collector.timer` for the schedule, and
`journalctl -u scrutiny-collector.service` for device results. A successful
process or active timer does not prove uploads succeeded: confirm the device
and fresh metrics in the dashboard.

Re-run the script to update, uninstall or abort. Automation can set
`SCRUTINY_COLLECTOR_ACTION=update|uninstall|abort`. An interrupted install
resumes its owned files; an installed invocation defaults to abort on EOF.
Updates replace only `/opt/scrutiny/scrutiny-collector`, retaining config,
unit customizations and timer state. Uninstall stops collection and removes
owned executable/units/markers, retaining native configuration, other
`/opt/scrutiny` contents and shared packages.
