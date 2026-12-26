---
slug: ironclaw
title: IronClaw
tags: [ai, agent, security]
logo: /assets/logos/ironclaw.webp
by: MickLesk
repo: https://github.com/nearai/ironclaw
site: https://github.com/nearai/ironclaw
port: 3000
cpu: 2
ram: 2048
disk: 8
maintainer: MickLesk
---

IronClaw is an Agent OS focused on privacy, security and extensibility.

## Notes

- Choose an AI provider in the container: `ironclaw onboard --no-service && systemctl restart ironclaw`
- Access the Web UI at `http://<ip>:3000`
- Log in with the token from `cat /root/.ironclaw/reborn/webui-token`
- Data and settings are in `/root/.ironclaw/reborn`
- IronClaw 1.x does not read the data of 0.x, so `update` leaves a 0.x installation as it is

## Links

- [GitHub](https://github.com/nearai/ironclaw)
