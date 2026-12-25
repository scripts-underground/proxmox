---
slug: opnsense-vm
title: OPNsense
tags: [firewall, network, router]
logo: /assets/logos/opnsense-vm.webp
by: michelroegl-brunner
repo: https://opnsense.org
site: https://opnsense.org
cpu: 4
ram: 8192
disk: 10
port: 443
maintainer: michelroegl-brunner
---

Creates an OPNsense firewall/router virtual machine on Proxmox VE with dual NIC support.

## Notes

- Requires a WAN bridge (default: vmbr1) and LAN bridge (default: vmbr0)
- OPNsense runs a DHCP server on LAN (192.168.1.1) from its first boot, even before it is installed. The VM is therefore not started by default; start it only when no other DHCP server serves the LAN bridge
- The image is the official installer. Start the VM, open its Console, log in as `installer` / `opnsense` and install to the first, empty disk; the second disk is the installer
- After the installation, remove the installer disk on the Proxmox VE host, or the installer starts again: `qm stop <vmid> && qm disk unlink <vmid> --idlist scsi1 --force && qm start <vmid>`
- Then log in as `root` / `opnsense`, or with the password you set in the installer. The web interface is `https://192.168.1.1` on LAN; WAN uses DHCP until you change it
- The VM does not start with the host until you turn that on: `qm set <vmid> --onboot 1`

## Links

- [Website](https://opnsense.org)
