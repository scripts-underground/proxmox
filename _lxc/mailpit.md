---
slug: mailpit
title: Mailpit
tags: [email, development, developer-tools]
logo: /assets/logos/mailpit.webp
by: CanbiZ
co_author: [alexindigo]
repo: https://github.com/axllent/mailpit
site: https://mailpit.axllent.org/
port: 80
cpu: 1
ram: 512
disk: 2
maintainer: alexindigo
---
Capture emails from development and test applications in an SMTP server with a web inbox and API.

## Notes

- Point your application at SMTP port `25` on the container and open `http://<ip>` (HTTP port `80`) to read captured mail. Mailpit does not forward or relay messages by default.
- On a fresh install, Postfix is stopped and disabled if its `inet_interfaces` setting is `loopback-only`, so Mailpit can bind SMTP port `25`. This also applies to customized Postfix configurations with that setting. The installer does not automatically restore Postfix if Mailpit fails to start.
- The web inbox, API and SMTP listener have no authentication by default. Use them on a trusted development network. To enable native authentication or TLS, edit `/etc/mailpit/mailpit.env` and restart `mailpit.service`. See the [Mailpit runtime options](https://mailpit.axllent.org/docs/configuration/runtime-options/) for settings such as `MP_UI_AUTH_FILE`, `MP_SMTP_AUTH_FILE`, and the UI and SMTP TLS certificate/key options.
- Captured messages persist in `/var/lib/mailpit/mailpit.db` across restarts and updates. Mailpit keeps the most recent 500 messages by default; `MP_MAX_MESSAGES` and `MP_MAX_AGE` configure retention.
- Install and update wait for Mailpit's HTTP database-readiness and SMTP greeting, EHLO and QUIT. If configured, they also check POP3 greeting, CAPA and QUIT, and a Mailpit metric on the separate Prometheus listener. They do not sign in, access a mailbox, submit a message or verify metric accuracy.
- For TLS, the local probe tries the concrete names in `MP_ALLOWED_HOSTS` for the web listener, or the concrete native `sans:` names when no concrete allowlist name is set. One name must validate against the certificate and the daemon's local CA trust, or an independently verified self-signed certificate. If native settings supply no concrete name for a listener, the probe verifies and pins the exact configured certificate. These checks do not establish public DNS or outside client trust.
- Existing containers with an older frozen `update` command: let any running update finish, then run the current [Mailpit source command](https://raw.githubusercontent.com/scripts-underground/proxmox/main/scripts/lxc/mailpit.sh) once as root **inside** the container:

  ```bash
  bash -c "$(curl -fsSL https://raw.githubusercontent.com/scripts-underground/proxmox/main/scripts/lxc/mailpit.sh)"
  ```

  This publishes the new frozen command before applying the app update. If activation fails afterwards, correct the reported service issue and run ordinary `update` to retry. A healthy unchanged release is checked without restarting it.
