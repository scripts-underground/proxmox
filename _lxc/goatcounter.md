---
slug: goatcounter
title: GoatCounter
tags: [analytics, privacy]
logo: /assets/logos/goatcounter.webp
by: CanbiZ
co_author: [alexindigo]
repo: https://github.com/arp242/goatcounter
site: https://www.goatcounter.com/
port: 80
cpu: 1
ram: 512
disk: 2
maintainer: alexindigo
---
Collect privacy-friendly website analytics with GoatCounter's lightweight dashboard and tracking integration.

## Notes

- Open `http://<ip>/` on HTTP port `80`. For a DNS name, set `var_lxc_domain` before installation and point that name at the container. IPv6-only installs require a DNS hostname. GoatCounter matches requests to the site hostname; if an IP-based site's address changes, use the native `goatcounter db update site` command to update its vhost.
- Read the initial administrator email and generated password as root inside the container at `/etc/goatcounter/credentials`. Set `var_lxc_admin_email` before installation to override `admin@goatcounter.localhost`. External email delivery is not configured.
- The default HTTP listener is for a trusted network. Login over HTTP is unencrypted. Configure HTTPS before exposing GoatCounter to untrusted networks; see the [upstream deployment guide](https://github.com/arp242/goatcounter#self-hosting-goatcounter).
- The SQLite database defaults to `/var/lib/goatcounter/db.sqlite3`. Set native server options in `/etc/goatcounter/goatcounter.env`, then restart `goatcounter.service`. If you change the public HTTP port, set `GOATCOUNTER_PUBLIC_PORT` to that port and `GOATCOUNTER_DOMAIN` to the site hostname or IPv4 address without the port so login cookies match the site. Updates preserve the database, settings and systemd overrides. GoatCounter applies pending database migrations on startup.
