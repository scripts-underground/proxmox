---
slug: tubearchivist
title: Tube Archivist
tags: [media, youtube, archiving]
logo: /assets/logos/tubearchivist.webp
by: MickLesk
repo: https://github.com/tubearchivist/tubearchivist
site: https://www.tubearchivist.com/
port: 80
cpu: 4
ram: 6144
disk: 30
maintainer: MickLesk
---

A self-hosted YouTube archiving solution. Automatically downloads your favorite YouTube channels and playlists to watch offline via a web interface.

## Setup

- Open `http://<ip>` for a new install. Sign in as `admin` with the initial `TA_PASSWORD` in the private `/opt/tubearchivist/.env` file (read it from the container console). Existing credentials are not reset.
- The native stack uses Python 3.14, Node 24, distro FFmpeg, Deno, Elasticsearch 8 and Redis. The included BgUtil 2.0.2 service listens only on `127.0.0.1:4416`. Tube Archivist uses it as its proof-of-origin token provider if no provider URL is already configured. Existing nonempty provider URLs are kept. A provider does not guarantee that YouTube will accept every download.
- By default `/youtube` holds media, and `/cache` holds artwork, SQLite and app state. `TA_MEDIA_DIR` and `TA_CACHE_DIR` in the EnvironmentFile select their locations. To use a Proxmox bind mount, first run `systemctl stop tubearchivist-beat.service tubearchivist-celery.service tubearchivist.service` inside the CT. Mount the host directory at a separate real path in the CT (not over an app symlink), move the existing data, and update the relevant setting. Make sure the CT's user ID mapping can access the data. Once the mount, data and environment changes are complete, run `systemctl start tubearchivist.service tubearchivist-celery.service tubearchivist-beat.service`. Keep backups of bind-mounted data separately from the CT root disk.

## Upgrading an older install

Back up the application environment, media, cache/SQLite and Elasticsearch data. Drain any running legacy `update` process. Do **not** use the old frozen updater for the first upgrade. Run the current source once as root **inside the Tube Archivist container**:

```bash
curl -fsSLo /root/tubearchivist-update.sh https://raw.githubusercontent.com/scripts-underground/proxmox/main/scripts/lxc/tubearchivist.sh &&
  bash /root/tubearchivist-update.sh
```

The one-time run publishes a replacement local `update` command before touching the app. The new launcher keeps an explicit `TA_PORT`, or migrates the positively identified old Nginx public listener (normally `8000`, not the private `8080`). Use your existing public URL and `TA_HOST` settings. The updater retires only the known app-owned Nginx site; it does not purge Nginx or rewrite other sites. If an independent site listens on the port needed by the app, or if a unit or route is not recognized, the updater stops before app changes. Resolve the reported conflict before retrying.

After publication, use `update` for ordinary upgrades and `update --clean` to rebuild the selected release. If a required step fails after publication, fix the reported problem and retry with `update`; it will retry the incomplete deployment even if the release version has not changed. Services can be stopped during a failed upgrade. Persistent data is retained, but database migrations are not automatically rolled back.

## Links

- [Website](https://www.tubearchivist.com/)
- [GitHub](https://github.com/tubearchivist/tubearchivist)
