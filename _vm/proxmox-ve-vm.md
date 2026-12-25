---
slug: proxmox-ve-vm
title: Proxmox VE (Nested)
tags: [proxmox, virtualization, hypervisor]
logo: /assets/logos/proxmox-ve-vm.webp
by: alexindigo
repo: https://www.proxmox.com
site: https://www.proxmox.com
cpu: 4
ram: 4096
disk: 30
port: 8006
maintainer: alexindigo
---

Creates a Debian 13 virtual machine prepared for Proxmox VE inside your existing Proxmox host: nested virtualization for sandboxed PVE environments.

## Notes

- Requires CPU with virtualization support (host CPU mode)
- Proxmox VE is not installed automatically. The script prints the steps, which follow the [official guide](https://pve.proxmox.com/wiki/Install_Proxmox_VE_on_Debian_13_Trixie)
- Cloud-Init sets the root password: your `VM_PASSWORD`, or a generated one the script prints
- After those steps, the PVE web interface is available on port 8006 of the VM

## Links

- [Website](https://www.proxmox.com)
- [Download](https://www.proxmox.com/downloads)
