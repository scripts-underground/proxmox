---
slug: haproxy
title: HAProxy
tags: [network, proxy]
logo: /assets/logos/haproxy.webp
by: CanbiZ
co_author: [alexindigo]
repo: https://github.com/haproxy/haproxy
site: https://www.haproxy.org/
port: 80
cpu: 1
ram: 512
disk: 4
maintainer: alexindigo
---
Use HAProxy to load-balance TCP and HTTP traffic across your own backend services.

## Notes

- Open `http://<ip>` for the read-only statistics page. Sign in as `admin` using the generated password in `/etc/haproxy/haproxy.cfg`, readable only by root inside the container.
- Use the default statistics listener on a trusted network. HTTP Basic authentication does not encrypt credentials. Configure native TLS or an HTTPS reverse proxy before broader exposure.
- No backend is configured by default. Use the commented frontend and backend examples in `/etc/haproxy/haproxy.cfg` to configure your servers. Move the stats listener to another port before binding a frontend to port `80`.
- Validate configuration changes with `haproxy -c -f /etc/haproxy/haproxy.cfg` before restarting `haproxy.service`. The updater preserves your configuration and upgrades only the HAProxy package.
