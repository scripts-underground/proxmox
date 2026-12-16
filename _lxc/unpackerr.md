---
slug: unpackerr
title: Unpackerr
tags: [arr, automation, download-utility]
logo: /assets/logos/unpackerr.webp
by: CanbiZ
co_author: [alexindigo]
repo: https://github.com/Unpackerr/unpackerr
site: https://unpackerr.zip/
port: ""
cpu: 1
ram: 512
disk: 2
maintainer: alexindigo
---
Automatically extract completed archives from a watched folder into a separate output directory.

## Notes

- Move complete archive-containing job folders into `/var/lib/unpackerr/watch`. Unpackerr waits one minute after a job stops changing before extracting. Each job gets a subfolder of `/var/lib/unpackerr/extracted`. Both the original archives and the extracted files are kept.
- The service runs as `unpackerr`. Make sure that account can read the input archives and traverse their directories. For custom paths, give the account write access to the output directory.
- Edit `/etc/unpackerr/unpackerr.conf` as root, then restart `unpackerr.service`. The log and recent extraction history live under `/var/lib/unpackerr`. Updates preserve settings, systemd overrides, archives and extracted files.
- The web UI is disabled by default, and no Starr integrations are configured. For optional integrations or the native web UI, see the [upstream configuration documentation](https://unpackerr.zip/). Configure authentication and restrict network access before enabling the web UI.
