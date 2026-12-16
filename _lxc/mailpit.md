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
