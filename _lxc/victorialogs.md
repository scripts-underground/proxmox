---
slug: victorialogs
title: VictoriaLogs
tags: [logging, monitoring]
logo: /assets/logos/victorialogs.webp
by: opastorello
co_author: [alexindigo]
repo: https://github.com/VictoriaMetrics/VictoriaLogs
site: https://victoriametrics.com/products/victorialogs/
port: 80
cpu: 2
ram: 2048
disk: 10
maintainer: alexindigo
---
Collect, store and query logs with the single-node VictoriaLogs server.

## Notes

- Open `http://<ip>/select/vmui/` on HTTP port `80` to query logs in VMUI. Send syslog to port `514` over TCP or UDP.
- HTTP and syslog are unauthenticated and unencrypted by default. Keep the native listeners on a protected, trusted network. Use an authorization and TLS proxy for HTTP and secure syslog transport before exposing either to untrusted networks. See the [upstream security guidance](https://docs.victoriametrics.com/victorialogs/security-and-lb/).
- Logs persist in `/var/lib/victorialogs`. The default retention is seven days. Set `VL_retentionPeriod` or change listeners in `/etc/victorialogs/victorialogs.env`, then restart `victorialogs.service`. Environment variable names use the `VL_` prefix and the native flag's exact capitalization, replacing dots with underscores (for example, `-syslog.listenAddr.tcp` becomes `VL_syslog_listenAddr_tcp`). Updates preserve saved settings, service overrides and logs.
- The release also installs `/opt/vlutils/vlagent-prod` and `/opt/vlutils/vlogscli-prod` for optional use. Only the VictoriaLogs server starts automatically.
