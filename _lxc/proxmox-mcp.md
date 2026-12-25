---
slug: proxmox-mcp
title: Proxmox Scripts MCP
tags: [proxmox, ai]
logo: /assets/logos/proxmox-mcp.webp
by: alexindigo
repo: https://github.com/scripts-underground/proxmox
site: https://github.com/scripts-underground/proxmox
port: 80
cpu: 1
ram: 512
disk: 4
maintainer: alexindigo
---

Use the [public hosted endpoint](https://proxmox-mcp.scripts-underground.workers.dev/mcp) with no installation required, or use this LXC script to self-host on your own network. Proxmox Scripts MCP is a read-only server for the scripts-underground LXC catalogue. Clients can search scripts, read notes and configuration options, and generate install commands as text.

## Notes

- Requires amd64. The installer verifies the pinned celld binary and prebuilt Worker bundle with SHA256.
- The Streamable HTTP endpoint is `http://<container-ip>/mcp` on port 80. Set `var_lxc_port` at install time to use a different port. The endpoint uses plain HTTP and has no authentication.
- Application files live in `/opt/proxmox-mcp`. The service runs as the `proxmox-mcp` system user with writable state and temporary files in `/var/lib/proxmox-mcp`.
- Listener settings are in `/etc/proxmox-mcp/service.env`. Worker settings are in `/etc/proxmox-mcp/.dev.vars`. If using a reverse proxy, add its hostname to `ALLOWED_HOSTS` and run `systemctl restart proxmox-mcp`.
- Run `update` inside the container to refresh the Worker bundle. Updates preserve both configuration files.

## Client setup

OpenCode V2 (merge into `opencode.json`):

```json
{"mcp":{"servers":{"proxmox-mcp":{"type":"remote","url":"http://<container-ip>/mcp"}}}}
```

Claude Code:

```sh
claude mcp add --transport http proxmox-mcp http://<container-ip>/mcp
```
