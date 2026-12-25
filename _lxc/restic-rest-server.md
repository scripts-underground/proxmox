---
slug: restic-rest-server
title: Restic REST Server
tags: [backup]
logo: /assets/logos/restic-rest-server.webp
by: alexindigo
repo: https://github.com/restic/rest-server
site: https://github.com/restic/rest-server
port: 80
cpu: 1
ram: 512
disk: 8
maintainer: alexindigo
---

REST backend for restic backups. Data is stored in `/opt/rest-server/data/`.

Fresh installations create the HTTP account `admin`. Read its generated password
from `/root/rest-server.creds` inside the container (root-only, mode `0600`).
Use `rest:http://admin:PASSWORD@IP/REPOSITORY/` as the restic repository URL,
replacing the placeholders. The restic repository encryption password is a
separate client secret, not the HTTP login password.

The login travels over plain HTTP, so use this server only on a trusted network or
through an encrypted tunnel.

Updates preserve existing accounts and credential files. They do not reset empty
or missing account files. On an older installation without an account, explicitly
create one inside the container with the native `htpasswd` tool: use
`htpasswd -B -c /opt/rest-server/data/.htpasswd admin` only when that file is absent,
or `htpasswd -B /opt/rest-server/data/.htpasswd admin` to add/set that account in
an existing file. Enter the chosen password at its prompt, keep the file root-owned
and mode `0600`, and restart `rest-server`. Do not use `-c` on an existing account
file: it would discard other users. This manual setup does not generate a
`/root/rest-server.creds` file.
