---
slug: rss-bridge
title: RSS-Bridge
tags: [rss]
logo: /assets/logos/rss-bridge.webp
by: CanbiZ
co_author: [alexindigo]
repo: https://github.com/RSS-Bridge/rss-bridge
site: https://rss-bridge.org/
port: 80
cpu: 1
ram: 512
disk: 4
maintainer: alexindigo
---

RSS-Bridge generates RSS and Atom feeds for websites that do not publish their own feeds. This installation uses Nginx, PHP-FPM and native curl.

## Notes

- Open `http://<ip>/` from a trusted network. RSS-Bridge has no default credentials, and enabled bridges can fetch URLs supplied by users. Configure HTTPS before sending credentials to a public instance.
- Keep settings in `/config/config.ini.php`. Store optional `whitelist.txt`, `DEBUG`, custom `*Bridge.php` and `*Format.php` files under `/config`; run `update --clean` to apply new or renamed files. The PHP service account must be able to read them. Files with duplicate basenames are refused, and names containing spaces are ignored.
- Keep cache data in `/var/cache/rss-bridge` or at an external path selected in the configuration. `/app` is managed release code and is replaced during updates.
- Run `update` inside the container to check for a release or `update --clean` to redeploy. Updates preserve the existing Nginx site, PHP-FPM pool, and `/config`. The update checks the native handler; maintenance mode is reported and retained when enabled.
- Sites that require curl impersonation or additional bridge-specific dependencies may need extra configuration.
