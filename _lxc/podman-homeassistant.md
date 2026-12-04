---
slug: podman-homeassistant
title: Podman Home Assistant
tags: [podman, smart-home]
logo: /assets/logos/podman-homeassistant.webp
by: tteck
repo: https://github.com/community-scripts/ProxmoxVE
site: https://www.home-assistant.io/
port: 8123
cpu: 2
ram: 2048
disk: 16
maintainer: tteck
---

Home Assistant is an open-source home automation platform that prioritizes local control and privacy. It connects smart home devices and services, automates routines, and provides customizable dashboards to monitor and control your home.

Home Assistant running as a Podman container with optional Portainer or Portainer Agent support.

## Notes

- Access the web UI at `http://<ip>:8123` to complete setup.
- During installation you will be prompted to optionally install Portainer or Portainer Agent.
- The update menu provides options to update system and containers, install HACS, install FileBrowser, or remove unused images.

## Links

- [Home Assistant Website](https://www.home-assistant.io/)
- [GitHub](https://github.com/community-scripts/ProxmoxVE)
