---
slug: owncloud-vm
title: ownCloud
tags: [operating-systems]
logo: /assets/logos/owncloud-vm.webp
by: tteck
repo: https://www.turnkeylinux.org/owncloud
site: https://www.turnkeylinux.org/owncloud
port: 80
cpu: 2
ram: 2048
disk: 12
maintainer: tteck
---

TurnKey ownCloud is an open-source file sharing server and collaboration platform that can store your personal content, like documents and pictures, in a centralized location.

## Notes

- Start VM when completed is disabled by default
- The image is an installer. After the script completes, start the VM, open its Console and install to the first, empty disk; the second disk is the installer
- After the installation, remove the installer disk on the Proxmox VE host, or the installer starts again: `qm stop <vmid> && qm disk unlink <vmid> --idlist scsi1 --force && qm start <vmid>`
- Then set the passwords the first boot asks for in the Console
- Install guide with details: `https://github.com/community-scripts/ProxmoxVE/discussions/144`

## Links

- [Website](https://www.turnkeylinux.org/owncloud)
