---
slug: proxmox-mcp
title: Proxmox Scripts MCP
tags: [proxmox, ai]
logo: /assets/logos/proxmox-mcp.webp
by: alexindigo
repo: https://github.com/scripts-underground/proxmox
site: https://github.com/scripts-underground/proxmox
port: 9876
maintainer: alexindigo
---

A read-only MCP server for the public scripts-underground LXC catalogue.
Agents can search scripts, read notes and variable descriptions, validate
overrides, retrieve source and generate install commands. Commands are returned
as text, never executed.

Connect to the [public hosted endpoint](https://proxmox-mcp.scripts-underground.workers.dev/mcp)
to use the read-only catalogue without authentication or server setup. The
instructions below are for self-hosting on a Proxmox server.

## Notes

- Run as root in the Proxmox host shell. Requires amd64; installs pinned celld
  0.6.3 with SHA256 verification and a prebuilt Worker bundle. No Node.js,
  Docker, Proxmox API token or guest access is required.
- This is not a Proxmox management server: it cannot inspect or change hosts,
  containers or VMs. Proxmox-management MCPs such as
  [ry-ops/proxmox-mcp-server](https://github.com/ry-ops/proxmox-mcp-server)
  can run alongside it as a separate satellite.
- Streamable HTTP endpoint: `http://<host-ip>:9876/mcp`. Only LXC discovery is
  supported. This endpoint has no authentication or TLS; use a trusted network
  or an HTTPS reverse proxy, not direct Internet exposure.
- Initial overrides: `var_mcp_bind` (default `0.0.0.0`), `var_mcp_port` (default
  `9876`), `var_mcp_artifacts` (default `https://scripts-underground.org`).
- Worker config is `/etc/proxmox-mcp/.dev.vars`: `ARTIFACTS_BASE_URL`,
  `ALLOWED_HOSTS` (comma-separated hostnames/IPs; ports ignored) and
  `ALLOWED_ORIGINS` (exact origins; empty rejects requests carrying Origin).
  The default Host allowlist includes localhost, 127.0.0.1, the host's hostname,
  FQDN and IPv4 addresses. Add reverse-proxy aliases explicitly.
- Listener config is `/etc/proxmox-mcp/service.env` (`MCP_BIND`, `MCP_PORT`).
  Restart with `systemctl restart proxmox-mcp` after config changes; read logs
  with `journalctl -u proxmox-mcp`.
- Runs as the dedicated `proxmox-mcp` system user. Application files live in
  `/opt/proxmox-mcp`; writable runtime state and HOME live in
  `/var/lib/proxmox-mcp`. The systemd service cannot write the application or
  configuration directories.
- Re-run for update / uninstall / abort. Set
  `PROXMOX_MCP_ACTION=update|uninstall|abort` for unattended use. Updates retain
  both config files. Uninstall removes the service, system user, application
  and runtime state; config removal is opt-in and unattended uninstall keeps it.

## Client setup

Claude Code:

```sh
claude mcp add --transport http proxmox-mcp http://<host-ip>:9876/mcp
```

OpenCode V2 (merge into `opencode.json`):

```json
{"mcp":{"servers":{"proxmox-mcp":{"type":"remote","url":"http://<host-ip>:9876/mcp"}}}}
```
