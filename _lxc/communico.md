---
slug: communico
title: Communico
tags: [chat, communication, matrix]
logo: /assets/logos/communico.webp
by: alexindigo
repo: https://github.com/thrudhame/communico
site: https://github.com/thrudhame/communico
port: 80
cpu: 2
ram: 2048
disk: 8
maintainer: alexindigo
---
Self-host a Matrix Home (Lighthouse) or a public Facade (Buoy) with one standalone executable. Home provides Matrix messaging and a browser Admin UI; a paired Facade gives Home a public entry point. See the [DigitalOcean one-click Facade guide](https://github.com/thrudhame/communico/blob/v0.1.3/deploy/digitalocean/README.md) to launch and pair a public Droplet with your Home server.

## Setup and use

Open `http://<ip>/` from a trusted network. The first-run wizard has no setup token or preset credentials. Choose Home or Facade; for Home you create the initial admin account in the wizard. Choose Admin bind `0.0.0.0` for LXC LAN access, and restrict that listener to a trusted network.

After Home setup, continue using `http://<ip>/` for the Admin UI. Matrix listens on port `8008`. On new LXC installs, the `communico` systemd service sets `COMMUNICO_ADMIN_HTTP_PORT=80`. This environment variable takes precedence over the port saved by the wizard or in the TOML config. To change the port, override the variable in a systemd service drop-in.

Optional ports include `443` for HTTPS, `8448` for federation TLS, and `8443` for the Facade link. Provide public clients with HTTPS via [Communico's managed TLS](https://github.com/thrudhame/communico/tree/v0.1.3#managed-facade-https) or a reverse proxy.

## Updates and backups

Run `update` inside the LXC. The updater verifies the selected release and replaces only the executable; it preserves the service configuration and data under `/var/lib/communico`. Run the operator CLI as the `communico` service user with `COMMUNICO_CONFIG=/var/lib/communico/config/communico.toml`. Follow the [upstream backup guidance](https://github.com/thrudhame/communico/tree/v0.1.3#backup-and-restore) for the configuration, store, media, and Facade pairing material. Install `gnupg` if you enable encrypted backups.

Existing installations keep their configured Admin port when updated. To opt in to port `80` on an existing Home installation, create `/etc/systemd/system/communico.service.d/admin-port.conf` with:

```ini
[Service]
Environment=COMMUNICO_ADMIN_HTTP_PORT=80
```

Then run `systemctl daemon-reload` and `systemctl restart communico`. The Admin bind address stays as you configured it.

## DigitalOcean one-click Facade

Choose an Ubuntu 24.04 LTS x86_64 Basic Droplet (1 vCPU, 1 GB RAM). Before launching, set up a Cloud Firewall for the `communico-facade-setup` tag and allow setup port `80` only from your trusted public IP. Apply the tag and paste the [cloud-init configuration](https://github.com/thrudhame/communico/blob/v0.1.3/deploy/digitalocean/cloud-init-facade.yaml) into Droplet User Data, or run `./deploy/digitalocean/create-droplet.sh --ssh-keys YOUR_SSH_KEY_ID` from a Communico checkout using the [doctl launcher](https://github.com/thrudhame/communico/blob/v0.1.3/deploy/digitalocean/create-droplet.sh).

Open the Droplet wizard, then exchange the pairing codes with your LXC Home's **Facade & TLS** page and restart Home as prompted. The [DigitalOcean Facade guide](https://github.com/thrudhame/communico/blob/v0.1.3/deploy/digitalocean/README.md) covers DNS, public TLS, and post-setup ports. These launch methods use upstream deployment files rather than a published Marketplace 1-Click listing.
