Globnotes is a self-hosted Markdown note-taking app where a note's title is its
path. Browse, search, and edit Obsidian vaults and nested Markdown trees in a
browser, using either Source or WYSIWYG editing. Notes are ordinary files;
application settings and the SQLite search index live separately in persistent
application state.

### Getting started

Fresh installs default to the latest stable Globnotes v3 with its source-pinned
Deno runtime on Debian 13. Open `http://<LXC-IP>/` on port **80** and complete the
setup screen immediately, before letting anyone else reach it. On the default
single-vault install, the first person to finish setup becomes its Admin.
Choose a login and password, set what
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
[configuration guide](https://github.com/alexindigo/globnotes/blob/v3.1.1/docs/configuration.md).

For the release-identity (`/_/api/config`) and fresh-setup (`/_/api/setup`)
checks, use the service's effective bind address, port and path prefix, and send
an allowed `Host` value when configured. v3 resolves defaults, the operator
TOML (which `GLOBNOTES_CONFIG` can select), then environment overrides. For
example, TOML can set `server.pathprefix = "/notes"` without
`GLOBNOTES__SERVER_PATHPREFIX`; both probe paths then start with `/notes`.
When probing from inside the container, use the matching loopback address for a
wildcard bind (`127.0.0.1` for `0.0.0.0`, `[::1]` for `::`).

Back up every vault's notes and attachments, not just `/var/lib/globnotes/notes`.
Include vault paths declared through `vaults.entries.<name>.path`
(`GLOBNOTES_<NAME>_PATH`) and vault directories created or adopted through the app
under the configured `vaults.basepath` (`GLOBNOTES__VAULTS_BASEPATH`).
Also back up the **entire state directory** and `/etc/globnotes`.
Under the state directory, `_/` holds accounts, the sign-in
signing key and instance vault records, including the registry on 3.1.
Each vault subdirectory holds its access, settings, search index, branding
and plugin data. Keep backups private; they contain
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
between release generations. If code rollback succeeds, that generation's
runtime lock returns with its executable and source.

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

If your container has a v3.0-era bundled updater, refresh it before updating
to v3.1. Pause scheduled updates and do not start manual updates. Let any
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
The `update` command selects a stable release on your current major line.
On 3.1 it uses the application's launch configuration to check the effective
listener and rejects reported notes or metadata paths that overlap the Deno
cache or installer-owned paths. It verifies the running process uses that cache.
It redeploys when the selected version differs, or when a pending retry or
`update --clean` forces deployment of the same version. An ordinary current-version
check does not stop the service or rebuild. On v2 the updater reports when v3
is held back for migration. On v3 it can publish `globnotes-offline` even on a
current-version check; a helper publication error on that path does not change
the release.

During a redeploy, the installed-version marker advances only after the candidate
reports the selected version and revision and passes the remaining checks.
If code or cache replacement, candidate verification, or marker publication
fails, the updater attempts to restore the prior code, cache, marker and running
state. It does not roll back persistent user data. If it reports
`recovery incomplete`, check which steps succeeded and inspect the retained paths.

The fixed updater publishes `globnotes-offline` before retiring the previous
generation, so a helper publication failure during a redeploy also triggers
rollback. An older bundled updater can return a helper publication error after
the new release and marker are already in place and the retired trees have been
removed. In that case, verify the installed release and service state rather
than assuming a rollback. The default Deno cache is `/var/cache/globnotes`; it
can grow with plugin use.

### AI agents (MCP)

Connect a client over Streamable HTTP at `http://<LXC-IP>/_/mcp`. If you set
`GLOBNOTES__SERVER_PATHPREFIX`, include that prefix before `/_/mcp`. MCP uses
the same vault permissions as the web app: use a bearer token for named-account
access or omit it to use Everybody else access. View access offers read tools
only. See upstream [docs/mcp.md](https://github.com/alexindigo/globnotes/blob/v3.1.1/docs/mcp.md)
for tokens and per-client setup.

MCP is on by default. Set `GLOBNOTES__MCP_ENABLED=false` to turn it off.
`GLOBNOTES__MCP_RATELIMIT` sets tool calls per minute per client (default `600`;
`0` disables the limit). On a LAN, set `GLOBNOTES__SERVER_ALLOWEDHOSTS` to the
names or IP addresses you use, separated by commas, to guard against DNS
rebinding. For example: `GLOBNOTES__SERVER_ALLOWEDHOSTS=globnotes.home,192.168.1.20`.
Put these settings in `/etc/globnotes/env` and restart the service.
