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
