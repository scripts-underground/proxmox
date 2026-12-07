---
slug: globnotes
title: Globnotes
tags: [notes, markdown]
logo: /assets/logos/globnotes.webp
by: alexindigo
repo: https://github.com/alexindigo/globnotes
site: https://github.com/alexindigo/globnotes
port: 80
cpu: 2
ram: 2048
disk: 8
maintainer: alexindigo
---

Globnotes is a self-hosted Markdown note-taking app where a note's title is its
path. Browse, search, and edit Obsidian vaults and nested Markdown trees in a
browser, using either Source or WYSIWYG editing. Notes are ordinary files;
application settings and the SQLite search index live separately in persistent
application state.

### Getting started

Fresh installs default to the latest stable Globnotes v3 with its source-pinned
Deno runtime on Debian 13. Open `http://<LXC-IP>/` on port **80** and complete the
setup screen immediately, before letting anyone else reach it. The first person
to finish setup becomes the vault Admin. Choose a login and password, set what
**Everybody else** can do (View, Edit or No access), and optionally add an
authenticator. No default password is installed. Plain HTTP works directly on
your LAN; no reverse proxy or TLS certificate is required.

### Configuration and backups

The `globnotes` system account runs the service. Edit `/etc/globnotes/env`
inside the container, then run `systemctl restart globnotes`. This file uses
systemd EnvironmentFile syntax, not shell syntax. Leave the separate installer
file `/opt/globnotes/runtime/release.env` alone.

| # | v3 variable | Installer default |
|---|---|---|
| 1 | `GLOBNOTES_GLOBNOTES_PATH` | `/var/lib/globnotes/notes` |
| 2 | `GLOBNOTES__METADATA_PATH` | `/var/lib/globnotes/state` |
| 3 | `GLOBNOTES__SERVER_HOST` | `0.0.0.0` |
| 4 | `GLOBNOTES__SERVER_PORT` | `80` |

v3 rejects old v2 setting names such as `GLOBNOTES_PATH`, `GLOBNOTES_INDEX_PATH`,
`GLOBNOTES_HOST` and `GLOBNOTES_PORT`. See the upstream
[configuration guide](https://github.com/alexindigo/globnotes/blob/v3.0.0/docs/configuration.md).

Back up the notes and attachments, the **entire state directory**, and
`/etc/globnotes`. Under the state directory, `_/` holds accounts, the sign-in
signing key and the vault binding. `globnotes/` holds vault access, settings,
the search index, branding and plugins. Keep backups private; they contain
password hashes, signing keys and possibly other secrets. Stop the service or
take a consistent snapshot. Include any vault-side plugin history and any
configuration files you keep outside `/etc/globnotes`.

To choose a different v3 state directory during installation, prefix the
complete install command with `var_lxc_globnotes_metadata_path='/srv/app state'`.
This is a path inside the container; the installer does not create a host bind
mount. Prepare any mounts separately and give `globnotes` access. Keep state
separate from notes, code, configuration and Deno cache. If you move data later,
move it yourself and restart with the new settings before running `update`.

The released `deno.lock` stays root-owned and unchanged through the frozen build.
The service uses a separate generated lock in
`/opt/globnotes/runtime/dependency-lock/deno.lock`, inside a private directory owned
by `globnotes`. Deno can record approved cached plugin imports there without
making the application root writable. Each release seeds its own runtime lock
from its released dependency metadata; plugin integrity entries are not merged
between release generations. Code rollback restores that generation's runtime
lock along with its executable and source.

### Offline account recovery (v3)

As root inside the container, run `systemctl stop globnotes.service` and wait
for it to stop. `globnotes-offline` uses the stock service's account, settings
and runtime. It refuses while the service is running or if the unit has been
customized. Do not delete the identity lock to force recovery.

Choose only the operation you need:

```bash
# Set a temporary password for an existing account; keep its authenticator.
globnotes-offline account reset-password --login recovery --password-stdin \
  < /root/private/globnotes-password

# Or create an account with a temporary password and no vault access.
globnotes-offline account create --login recovery --password-stdin \
  < /root/private/globnotes-password

# Or remove a lost authenticator; keep the current password.
globnotes-offline account disable-totp --login recovery

# Grant an existing account Admin access if needed.
globnotes-offline vault grant-admin --vault globnotes --login recovery
```

For create or reset, put one password on one line in a root-only file (mode
`0600`) in a private directory inside the container. Never give a password as
an argument. Remove the file after use. Check the command result, then run
`systemctl start globnotes.service`. Change the temporary password at next
sign-in.

### Updates and existing v2 installs

Existing v2 installs stay on 2.x until a migration tool ships. Do not point a
v2 install at v3 or rename its settings to try to migrate it. This script does
not migrate older Python-based installs either.

If your container still has an older bundled updater, refresh it before running
`update`. Pause scheduled updates and do not start manual updates. Let any
running update finish before refreshing. Run this as root **inside the installed
container**, not on Proxmox:

```bash
refresh_globnotes_updater() {
  local script
  script=$(curl -fsSL https://raw.githubusercontent.com/scripts-underground/proxmox/main/scripts/lxc/globnotes.sh) || return "$?"
  if [[ -z "$script" ]]; then
    printf 'Globnotes updater download was empty.\n' >&2
    return 1
  fi
  bash -c "$script" -- --refresh-updater
}
refresh_globnotes_updater
```

This replaces the `update` command without changing the service, configuration
or data. Resume scheduled updates and run `update` only after refresh succeeds.
The `update` command installs newer stable releases on your current major line.
On v2 it reports when v3 is held back for
migration. On v3 it installs `globnotes-offline` if missing, even if you are
already on the current release.

A no-update check does not stop the service. A failed build or publication restores
the prior code/cache and prior running state; persistent user data is never rolled
back over new writes. The installed-version marker advances only after the new
service reports the selected version and revision. Successful updates immediately
remove their own retired code/cache trees. The default Deno cache is
`/var/cache/globnotes`; it can grow with plugin use.

### AI agents (MCP)

Connect a client over Streamable HTTP at `http://<LXC-IP>/_/mcp`. If you set
`GLOBNOTES__SERVER_PATHPREFIX`, include that prefix before `/_/mcp`. MCP uses
the same vault permissions as the web app: use a bearer token for named-account
access or omit it to use Everybody else access. View access offers read tools
only. See upstream [docs/mcp.md](https://github.com/alexindigo/globnotes/blob/v3.0.0/docs/mcp.md)
for tokens and per-client setup.

MCP is on by default. Set `GLOBNOTES__MCP_ENABLED=false` to turn it off.
`GLOBNOTES__MCP_RATELIMIT` sets tool calls per minute per client (default `600`;
`0` disables the limit). On a LAN, set `GLOBNOTES__SERVER_ALLOWEDHOSTS` to the
names or IP addresses you use, separated by commas, to guard against DNS
rebinding. For example: `GLOBNOTES__SERVER_ALLOWEDHOSTS=globnotes.home,192.168.1.20`.
Put these settings in `/etc/globnotes/env` and restart the service.
