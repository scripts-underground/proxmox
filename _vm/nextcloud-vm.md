---
slug: nextcloud-vm
title: Nextcloud
tags: [cloud, storage, collaboration]
logo: /assets/logos/nextcloud-vm.webp
by: tteck
repo: https://nextcloud.com
site: https://www.turnkeylinux.org/nextcloud
port: 80
cpu: 2
ram: 2048
disk: 12
maintainer: tteck
---

Creates a TurnKey Nextcloud virtual machine on Proxmox VE. Self-hosted cloud storage and collaboration platform.

## Notes

- Based on TurnKey Linux Nextcloud appliance
- Start VM when completed is disabled by default
- The image is an installer. After the script completes, start the VM, open its Console and install to the first, empty disk; the second disk is the installer
- After the reboot, set the passwords in the Console, then remove the installer disk: `qm disk unlink <vmid> --idlist scsi1 --force`
- The Console then shows the address of the web interface

## Links

- [Website](https://nextcloud.com)
