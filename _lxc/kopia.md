---
slug: kopia
title: Kopia
tags: [backup]
logo: /assets/logos/kopia.webp
by: alexindigo
repo: https://github.com/kopia/kopia
site: https://kopia.io
port: 80
cpu: 1
ram: 1024
disk: 8
maintainer: alexindigo
---

Kopia is an encrypted backup tool with deduplication, compression, and snapshot support. This LXC runs the repository server with the built-in web UI. Connect Kopia clients to back up to this server.

Open `https://<container-IP>:80` for the TLS-enabled setup UI. Configure its login using `--server-username` and `--server-password` in `kopia.service` (initially `kopia` / `kopia`), then run `systemctl daemon-reload && systemctl restart kopia`. Repository users and passwords are separate from these UI credentials.
