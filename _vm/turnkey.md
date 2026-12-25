---
slug: turnkey
title: TurnKey
tags: [operating-systems]
logo: /assets/logos/turnkey.webp
by: tteck
repo: https://www.turnkeylinux.org/
site: https://www.turnkeylinux.org/
cpu: 2
ram: 2048
disk: 8
maintainer: tteck
---

Creates a virtual machine for a TurnKey GNU/Linux appliance. TurnKey is an open-source project with about 100 ready-to-use appliances, each pre-configured for one application or service.

## Notes

- The script lists the appliances from the official TurnKey mirror, each at its newest version. Set `VM_URL` to use a specific ISO
- Start VM when completed is disabled by default
- The image is an installer. After the script completes, start the VM, open its Console and install to the first, empty disk; the second disk is the installer
- After the installation, remove the installer disk on the Proxmox VE host, or the installer starts again: `qm stop <vmid> && qm disk unlink <vmid> --idlist scsi1 --force && qm start <vmid>`
- Then set the passwords the first boot asks for in the Console

## Links

- [Website](https://www.turnkeylinux.org/)
