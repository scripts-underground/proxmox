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
Self-host a Matrix Home (Lighthouse) or a public Facade (Buoy) with one standalone executable. Home provides Matrix messaging, a browser Admin UI and automated encrypted backups. A paired Facade gives Home a public entry point without opening ports on your home router. See the [installation guide](https://github.com/thrudhame/communico/blob/v0.2.0/docs/INSTALL.md).

## Setup and use

Open `http://<ip>/` from a trusted network. Choose **Home server**, **Facade**, or **Restore from backup**. Home setup creates your first admin account. The new installer suggests Admin bind `0.0.0.0`, for LXC LAN access, and port `80`; keep the listener restricted to your trusted network. Setup of a new identity has no preset credentials or setup token. Restoring an identity requires a recovery code.

With those defaults, the Admin UI stays at `http://<ip>/` after Home setup. The wizard saves your chosen bind and port in `/var/lib/communico/config/communico.toml`; new installs no longer force the Admin port through an environment variable. Matrix clients use a separate listener on `8008`. Use a Matrix client such as Element X, FluffyChat or Cinny, not the Admin UI, to chat.

Optional ports include `443` for HTTPS, `8448` for federation TLS, and `8443` for the Facade link. For public clients, configure [Matrix discovery](https://github.com/thrudhame/communico/blob/v0.2.0/docs/INSTALL.md#matrix-discovery) and HTTPS via [managed TLS or a reverse proxy](https://github.com/thrudhame/communico/blob/v0.2.0/docs/FACADE.md). Federation and a public Facade remain optional.

## Automated backups and recovery

In v0.2.0, open **Admin > Backups** to create a recovery kit and configure encrypted incremental backups. Destinations include local folders, mounted SMB/NFS storage, S3-compatible services, SFTP and WebDAV, with schedules as often as every 15 minutes, retention, storage checks and restore drills. The installer does not choose destinations, generate recovery keys or start backups for you.

Recovery-kit creation/export and initial Restore require HTTPS or loopback HTTP, not plain LAN HTTP. If SSH access to the container is configured, forward its Admin port with `ssh -N -L 8080:127.0.0.1:80 <ssh-user>@<container-ip>` and open `http://127.0.0.1:8080/`. Substitute your saved Admin port for `80` after setup. This tunnel requires an Admin bind of `0.0.0.0` or `127.0.0.1`; use HTTPS if you keep a LAN-IP-only bind.

Keep the recovery kit off-server, separately from the backups. A folder on the LXC's own disk is not protection against losing that disk. Each person should also save their Matrix chat recovery key: a server backup cannot decrypt their encrypted chat history.

SMB/NFS destinations must already be mounted and writable by the `communico` service user. In an unprivileged LXC, arrange the Proxmox host-side mount/bind mount and UID/GID mapping accordingly; do not make the container privileged just to mount a NAS. The script does not mount shares, change NAS permissions or install backup schedules outside Communico.

For a replacement Home, fence the original server so it cannot serve the same Matrix identity. In a new container, choose **Restore from backup** before creating a new identity, supply the recovery kit, and read the one-use recovery code from `journalctl -u communico` inside the container. Keep that code private. Facade recovery uses the operator CLI, not the Home restore wizard.

Run operator commands as the service user, from its working directory, using the same config and temporary directory as the service. For example, this prints the recovery command's usage without starting a restore:

```sh
runuser -u communico -- sh -c 'cd /var/lib/communico && COMMUNICO_CONFIG=/var/lib/communico/config/communico.toml TMPDIR=/var/cache/communico/tmp /usr/local/bin/communico backup-recover'
```

If you changed the temporary directory or config path, use those values instead. See the [upstream backup and recovery guidance](https://github.com/thrudhame/communico/blob/v0.2.0/docs/BACKUP.md). Its older manual `backup`/`restore` commands use a different format; their optional OpenPGP encryption needs `gnupg`. Automated backups have built-in encryption and do not need that package. Including managed HTTPS certificates and ACME keys is a separate, default-off option in **Admin > Backups**.

## Updates and existing installations

Run `update` inside the LXC. The updater verifies the selected release's checksum and version, then replaces only the executable. It preserves service files, overrides and data under `/var/lib/communico`, including the saved Admin port and backup configuration. Application data migrations remain Communico's responsibility.

Existing containers keep their installed update command. To run the latest script's update path, copy the command from this page and run it **inside the existing container**, not on the Proxmox host. This does not replace the saved service or silently remove old port overrides.

Earlier installations may have `Environment=COMMUNICO_ADMIN_HTTP_PORT=80` in the unit or a drop-in. That variable still takes precedence over the wizard and TOML. To deliberately let the saved TOML port take over, first check it, then remove that override using `systemctl edit --full communico` or edit the drop-in that supplies it. Reload systemd and restart Communico.

To deliberately pin a port instead, create `/etc/systemd/system/communico.service.d/admin-port.conf`:

```ini
[Service]
Environment=COMMUNICO_ADMIN_HTTP_PORT=80
```

Then run `systemctl daemon-reload` and `systemctl restart communico`. The Admin bind address stays as you configured it. Protect the service's configuration, store, media and pairing material before upgrading.

## DigitalOcean one-click Facade

Choose an Ubuntu 24.04 LTS x86_64 Basic Droplet (1 vCPU, 1 GB RAM). Before launching, set up a Cloud Firewall for the `communico-facade-setup` tag and allow setup port `80` only from your trusted public IP. Apply the tag and paste the [cloud-init configuration](https://github.com/thrudhame/communico/blob/v0.2.0/deploy/digitalocean/cloud-init-facade.yaml) into Droplet User Data, or run `./deploy/digitalocean/create-droplet.sh --ssh-keys YOUR_SSH_KEY_ID` from a Communico checkout using the [doctl launcher](https://github.com/thrudhame/communico/blob/v0.2.0/deploy/digitalocean/create-droplet.sh).

Open the Droplet wizard, then exchange the pairing codes with your LXC Home's **Facade & TLS** page and restart Home as prompted. The [DigitalOcean Facade guide](https://github.com/thrudhame/communico/blob/v0.2.0/deploy/digitalocean/README.md) covers DNS, public TLS, and post-setup ports. These launch methods use upstream deployment files rather than a published Marketplace 1-Click listing.
