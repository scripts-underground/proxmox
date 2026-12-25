---
slug: debian-vm
title: Debian 12
tags: [operating-system, debian, linux]
logo: /assets/logos/debian-vm.webp
by: MickLesk
repo: https://www.debian.org
site: https://www.debian.org
cpu: 2
ram: 2048
disk: 8
maintainer: MickLesk
---

Creates a Debian-based virtual machine with configurable resources.

Standard Debian VM template for Proxmox VE. Supports resource customization.

## Notes

- Compatible with Proxmox VE 8.x
- SSH key injection supported
- Cloud-init ready: log in as `root` with your `VM_PASSWORD`, or the generated password the script prints
