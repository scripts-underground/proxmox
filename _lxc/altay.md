---
slug: altay
title: Altay
tags: [calendar, contacts, dav, family]
by: alexindigo
repo: https://github.com/alexindigo/altay
site: https://github.com/alexindigo/altay
port: 80
cpu: 1
ram: 512
disk: 4
maintainer: alexindigo
---
Altay Home keeps a family's calendars and contacts, with browser administration,
CalDAV and CardDAV. This installs the standalone x86_64 or arm64 executable,
not Docker, a database server or an application runtime. An optional public
Facade can be added later. See the [v0.1.0 installation guide](https://github.com/alexindigo/altay/blob/v0.1.0/docs/INSTALL.md).

## First setup

Open `http://<ip>/` on your trusted home network. Inside the container, run
`journalctl -u altay` and use the latest `setup code=...` line to create the first
admin and calendar. An address book is created too. Each restart changes the code;
there are no preset credentials. Keep the code private.

HTTP sends passwords without encryption. Keep port 80 restricted to your trusted
LAN, never forward it from the internet, and arrange HTTPS before adding devices.
You can do the first setup after configuring HTTPS instead.

## HTTPS and devices

Set a stable DNS name in your home DNS to the container's address. In
`/etc/altay/altay.toml`, set `name` to that name, and under `[https]` set
`certificate` and `key` to the full-chain PEM and unencrypted private-key paths.
Both files must be readable by the `altay` user and outside `/root` and `/home`,
which the service cannot access. For example, use a protected directory under
`/etc/altay/certificates`. Provision a certificate trusted by your devices;
DNS-based certificate issuance needs no router port forwarding.

Run `systemctl restart altay`, then open `https://<your-name>/`. Altay serves
HTTPS itself on port 443. Do not put a TLS-terminating proxy in front of it:
Altay needs the real caller address and must handle device passwords itself.
Optional listener settings belong in [TOML](https://github.com/alexindigo/altay/blob/v0.1.0/defaults/altay.toml).
If you change the HTTPS port, keep the same number inside and outside.

Add family members under **People** and phones/computers under **Devices**.
Each device gets its own one-time password. iPhone/Mac setup can use a profile.
In v0.1.0 the profile was installed on a real iPhone, but actual syncing on that
phone was not tried; simulator and desktop tests are not that proof.

For access away from home, follow the upstream guide to provision and pair a
separate Facade later. It can obtain the shared certificate; leave local
certificate/key settings empty for that route. This script installs Home only,
and does not provision public DNS, certificates, a Facade or router rules.

## Files and operator commands

The executable is `/usr/local/bin/altay`; the systemd unit is
`/etc/systemd/system/altay.service`. The no-login `altay` account owns private
mode-0700 state in `/var/lib/altay` on local disk. Its SQLite database and keys
must not be put on a network share. Settings are root-owned in `/etc/altay`;
the stock working directory is `/etc/altay`. Runtime scratch uses
`/var/cache/altay/tmp`.

Commands need the same user, working directory and effective settings as the
service. These examples match the stock service. If you changed its user,
working directory, `ALTAY_CONFIG`, environment or temporary directory, use those
same values, including any EnvironmentFile overrides.

```sh
runuser -u altay -- sh -c 'cd /etc/altay && ALTAY_INSTALLATION=service TMPDIR=/var/cache/altay/tmp /usr/local/bin/altay health'
runuser -u altay -- sh -c 'cd /etc/altay && ALTAY_INSTALLATION=service TMPDIR=/var/cache/altay/tmp /usr/local/bin/altay backup /var/backups/altay/manual-1.sqlite'
runuser -u altay -- sh -c 'cd /etc/altay && ALTAY_INSTALLATION=service TMPDIR=/var/cache/altay/tmp /usr/local/bin/altay password anna'
```

The password command prompts privately; never put a password on the command line.
Use a new backup filename each time. Backups are **not encrypted** and contain
the entire family's data and keys. Keep them private and copy them off-machine.
Certificates and their private-key files must be backed up separately.
Never copy the live SQLite database or its WAL instead of a native backup.

To restore, stop Altay first:

```sh
systemctl stop altay
runuser -u altay -- sh -c 'cd /etc/altay && ALTAY_INSTALLATION=service TMPDIR=/var/cache/altay/tmp /usr/local/bin/altay restore /var/backups/altay/manual-1.sqlite'
systemctl start altay
```

Altay keeps the previous database as `before-restore-<time>.sqlite` beside it.
Keep that file until you are sure it is no longer needed. Sign in again and
review devices and permissions: changes after the backup are not in it, including
device removals. With a Facade, read the upstream restore guidance before acting.

## Updates and recovery

Inside the container, stop Altay yourself before installing an update, then start
it yourself afterward:

```sh
systemctl stop altay
update
systemctl start altay
```

Run each command separately and check its result before continuing. A due or
forced update refuses while Altay is running, transitioning or has a live process,
or when its stopped state cannot be confirmed. An ordinary `update` that finds
no newer release remains harmless while running: no backup, publication or
service control. `update --clean` forces same-release redeployment and requires
the same manual stop/start.

While stopped, the script verifies the selected release checksum and version,
makes a native backup under `/var/backups/altay/pre-update.*/home.sqlite` using
the loaded service's intended User/Group, working directory and environment
(including EnvironmentFiles), and retains the previous executable under
`/var/lib/scripts-underground/altay-update/recovery.*/executable`, then replaces
only the executable. Config, units/drop-ins, certificates and data stay in place;
the application owns database migrations. The updater never stops, starts or
restarts Altay, including on failure. After a successful update, start it and use
the matching native `health` command above and `journalctl -u altay` to check it.

If the service uses another non-root numeric UID, its private backup root is
`/var/backups/altay-<uid>` instead. Existing `/var/backups/altay` permissions and
earlier backups are not changed. An existing root with unsafe type, ownership or
permissions is refused, not repaired automatically.

If you edit the unit, run `systemctl daemon-reload` deliberately before updating;
the updater refuses a stale loaded unit rather than reloading it. Settings and
EnvironmentFiles select the stopped maintenance context, not a previous process's
historical selection. Stopped-state checks run before backup and publication too,
but do not lock out another administrator starting Altay.

Keep those private backups and recovery files, including after a failure. A failed
update leaves the framework's update pending for a fresh stopped `update` retry.
Review its error and retained recovery paths before deciding to start Altay; the
updater does not automatically restore a database or downgrade an application. Going
back to an older release may need its matching backup and loses later writes.
If the updater reports unsupported custom execution context, correct or reproduce
that context deliberately before trying again; it must not back up an empty
default database instead.

With a Facade, update the Facade before Home. Nothing in this installer
automatically deletes application data or old backups.
