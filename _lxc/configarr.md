---
slug: configarr
title: Configarr
tags: [arr]
logo: /assets/logos/configarr.webp
by: finkerle
repo: https://github.com/raydak-labs/configarr
site: https://github.com/raydak-labs/configarr
port: 0
cpu: 1
ram: 512
disk: 4
maintainer: finkerle
---
Configuration management tool for the Arr stack. Automates config across multiple Arr apps.

## Notes

- No web UI. Write your settings to `/opt/configarr/config.yml` and secrets to `/opt/configarr/secrets.yml`.
- A timer applies them every 5 minutes. See the last run with `journalctl -u configarr-task`.

## Links
- [GitHub](https://github.com/raydak-labs/configarr)
