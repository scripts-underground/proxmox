---
slug: pingvin-share
title: Pingvin Share
tags: [file-sharing]
logo: /assets/logos/pingvin-share.webp
by: alexindigo
repo: https://github.com/stonith404/pingvin-share
site: https://github.com/stonith404/pingvin-share
port: 80
cpu: 2
ram: 2048
disk: 8
maintainer: alexindigo
---

Pingvin Share is a self-hosted file-sharing platform with expiring links — a WeTransfer alternative. Upload files through the web UI, generate share links with optional passwords and expiration dates.

## Notes

- Settings are in `/opt/pingvin-share/.env`; shares and the database are in `/opt/pingvin-share/data`.
- Three services run the app: `pingvin-share-backend`, `pingvin-share` (web interface) and `caddy` (port 80).
