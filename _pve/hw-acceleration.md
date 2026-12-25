---
slug: hw-acceleration
title: LXC Hardware Acceleration
tags: [proxmox, gpu, hardware, passthrough]
logo: /assets/logos/hw-acceleration.webp
by: MickLesk
repo: https://github.com/community-scripts/ProxmoxVED
site: https://github.com/community-scripts/ProxmoxVED
maintainer: MickLesk
---

Enables hardware passthrough for USB, Intel, NVIDIA, and AMD GPUs inside privileged LXC containers.

## Notes

- Requires Proxmox VE 8.1+
- Only supports privileged LXC containers
- Interactive menu system via whiptail
- USB passthrough covers serial adapters (`/dev/ttyUSB0-1`, `/dev/ttyACM0-1`)
- Earlier versions of the USB option also added `lxc.cgroup2.devices.allow: a` and an empty `lxc.cap.drop:` to the container configuration. Those two lines give the container access to every host device; remove them if you used it.

## Links

- [GitHub](https://github.com/community-scripts/ProxmoxVED)
