---
slug: docker-vm
title: Docker
tags: [docker, container, virtualization]
logo: /assets/logos/docker-vm.webp
by: thost96
repo: https://www.docker.com
site: https://www.docker.com
cpu: 2
ram: 4096
disk: 10
maintainer: thost96
---

Creates a virtual machine for Docker on Proxmox VE. Docker itself is installed by hand after the first boot.

## Notes

- Supports Debian 12/13 and Ubuntu 22.04/24.04
- Optional Cloud-Init support for SSH key and network configuration
- Docker is not pre-installed. Install it in the VM: `curl -fsSL https://get.docker.com | sh`
- Debian without Cloud-Init lets `root` log in on the console without a password

## Links

- [Website](https://www.docker.com)
