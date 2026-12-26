---
slug: clean-lxcs
title: PVE LXC Cleaner
tags: [proxmox]
logo: https://cdn.jsdelivr.net/gh/selfhst/icons@main/webp/linuxcontainers.webp
by: tteck
maintainer: community-scripts
---

This script provides options to delete logs and cache, and repopulate apt lists for Ubuntu and Debian systems.

## Notes

- Execute within the Proxmox shell
- Supports Alpine, Debian, and Ubuntu containers
- Select containers to exclude from cleaning
- A stopped container is started for the cleaning, waits for a network address, and is shut down again

## Links

- [GitHub](https://github.com/community-scripts/ProxmoxVED)
