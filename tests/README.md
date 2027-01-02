# Tests

## What CI runs

`tests/ci` runs everything that needs only a disposable VM, root and disk scratch
space: `tests/standalone/`, the registered fixtures without external inputs, and each
`tests/runtime-hooks/` member. Some suites bind themselves to a prepared guest before
they start; CI runs the body of those that need nothing else from it. Every pull request runs it, and a failure stops the
deployment. It ends with the list of suites it did not run. Those need the prepared
guest and `tests/run`, see [Guest suites](#guest-suites).

New tests that need no guest context go in `tests/standalone/`.

## Real installs

`.github/workflows/app-installs.yml` installs HedgeDoc, Pingvin Share, Storyteller,
Scrutiny, InfluxDB, Redis, SFTPGo, Whisparr, Ombi, Shiori, Configarr, Recyclarr,
IronClaw (Debian and Alpine), Mafl, Communico and Altay for real, on pull requests that touch them or `misc/`, or when started by hand.
For each app `tests/installs/run.sh` runs the normal install command from the checkout,
uses the app, runs `update` and, where supported, `update --clean`, restarts the container, and
checks after each step that the app answers and the stored data is still there.

The container is unprivileged LXC made from Proxmox's own Debian 13 or Alpine template. The whole
framework runs unchanged; only the Proxmox VE commands (`pct`, `pvesm`, `pveam`, ...)
are modeled, in `run.sh`. It does not prove anything about Proxmox VE itself or its
AppArmor profile. The script changes the machine it runs on, so use it only on a
throwaway one.

To add an app, add `tests/installs/<slug>.sh` with `UNITS`, `app_serves`, `app_create`
and `app_kept`, and list it in the workflow.

Altay's real published executable serves its embedded setup page and health
endpoint as a non-root service. The case creates the first admin, calendar and
address book through the public API, configures fixture-CA-trusted native HTTPS
(hostname verification stays enabled), and writes/reads CalDAV and CardDAV data.
An operator-selected TOML file, environment file and working directory select a
different database and HTTP health port. An ordinary no-update remains harmless
while running. App-owned acceptance then forces running refusals (including edited
selectors), explicitly stops Altay, updates while stopped, checks exactly one new
native backup and no automatic start, and starts Altay manually. After another
real container reboot, trusted HTTPS, health, login and DAV consumers read the
same records and retained settings/unit/certificate metadata. Restoring that
exact update backup and a separate active native backup proves earlier values
return; restoring each call's newly retained before-restore database proves its
changed values too. A custom non-root account repeats stopped maintenance,
private backup-root and restore/privacy checks without altering prior backups.
Only disposable synthetic fixture credentials are used. This is Home packaging
qualification, not real phone sync, public Facade or live ACME qualification.

## Real VM installs

`.github/workflows/vm-installs.yml` runs every installer in `scripts/vm/` on a real
Proxmox VE 9, on pull requests that touch them or their framework files, or when started
by hand. `tests/vm-installs/proxmox.sh` installs Proxmox VE in a QEMU guest on the runner;
the disk is cached for a week. `tests/vm-installs/installers.sh` runs in that guest, one
group of installers per job, on LVM-thin and on directory storage. Only the menus are
answered by a stand-in. `qm`, `pvesm`, `pvesh` and the downloads are real.

Each VM is checked through `qm` and `pvesm`: disks, firmware, cloud-init, network and
status. Every VM that prints a root password is logged in to with it, Home Assistant
answers on port 8123, and the OPNsense and TurnKey images start from the second disk, which
the printed command then removes. No appliance is installed to its disk. The `debian`
group also runs the body of `tests/nvidia-integration.test.sh`.

A runner may offer no working KVM to VMs inside the guest. The job then says so, adds
`--kvm 0` to `qm create`, uses the CPU model `max` in place of `host`, and skips the Home
Assistant answer.

A new script in `scripts/vm/` needs a line in `DEFAULTS` and a place in one of the groups.

## Guest suites

`.github/workflows/guest-suites.yml` runs the suites that `tests/ci` leaves out, unchanged
and through `tests/run`, on pull requests that touch `misc/`, `scripts/` or `tests/`, or when
started by hand. It uses the same Proxmox VE guest and cached disk as the VM installs.
`tests/guest-suites/suites.py` has one group of suites per job, and the modes that do not run,
with the reason. A new suite needs a line there; `tests/standalone/guest-suites.test.py` checks it.

| # | File in `tests/guest-suites/` | Part |
|---|---|---|
| 1 | `run.sh` | Runs on the runner. Reports every suite by name, with the output of failed ones. |
| 2 | `guest.sh` | Runs in the guest: packages, storages, the template, and the apps that a probe expects to find installed. |
| 3 | `context.py` | Runs in the guest and writes one schema 1 context per suite. It reads every fact from the machine. |
| 4 | `inputs.py` | Downloads the named inputs, see [Where the inputs come from](#where-the-inputs-come-from). |
| 5 | `preserve.py` | Checks the evidence of a finished container on the runner and acknowledges it. |

The checkout reaches the guest without its history, so the source under test is one new
commit of exactly those files. The guest is made for one workflow run and lost afterwards.
Nobody owns or inspected it, so the two provenance hashes of its target receipt belong to
files that say this: `owner.json` names the workflow run, `readiness.json` has the versions,
storages and volumes found before the first suite.

A suite that made a container ends with status 75. `run.sh` then copies the evidence to the
runner, `preserve.py` reads the copy back and compares every hash, and only then does
`tests/run --finalize` remove the container. The copy lasts as long as the runner. It is not
uploaded, because it can hold cookies and passwords of the test apps. A failed suite prints its
last errors, failed commands and the end of its logs, and the job uploads its logs and small records.

GitHub's network drops ping, and the framework takes that for no internet. In the jobs that
make containers, `guest.sh` therefore lets the guest answer ping for every address, and checks
from the containers' bridge that this and a real download work. The thin pool has room for all
containers of a job, because a failed suite keeps its own.

The `romm` and `globnotes` jobs install their app first, with its normal command and a
creation tag. Globnotes is the `custom` fixture: 2.3.3, updated by the suite.

## Per-app runtime hooks

`maintenance-runtime-hooks` remains one registered suite with the same public
runner and `MAINTENANCE_REFERENCES` binding. Its entrypoint discovers regular
`tests/runtime-hooks/*.sh` files in sorted order and runs each in its own process.
Every member must exit zero and end with exactly one
`RUNTIME_HOOKS_RESULT failures=0` line; missing results and empty discovery fail.

Add or fix an app in its own file only. Cold-hook members source
`tests/lib/runtime-hooks/harness.sh`, declare `script_type=lxc` or
`script_type=addon`, `app`, `variants`, and `hook_paths`
(source path/fixture-relative path pairs), define `runtime_hooks_model`,
`runtime_hooks_setup`, and `runtime_hooks_assert`, then call
`runtime_hooks_main "$@"`. Optional `runtime_hooks_expected`,
`runtime_hooks_retry_needed`, and `runtime_hooks_retry_assert` callbacks customize
expected status, retry eligibility, and retry checks. `runtime_hooks_variant`
selects a role (`install`, `update`, `uninstall`) or fault before setup;
`fresh` defaults to install and other variants default to update. Setup may write
`$c/context.sh` with nondefault producer-supported settings and `$c/stdin` with
prompt answers. `runtime_hooks_more_cases` can retain an app's larger fault matrix
while using `runtime_hooks_prepare` and `runtime_hooks_invoke` for each role.
Callbacks use the current case variables (`c`, `role`, `fault`, `mode`, `variant`,
`rc`, `expected`); model callbacks run in the isolated cold child. The harness
owns case directories, namespace setup, generic checks and pending retries, never
app selection. Every harness role uses `misc/bundle.func`'s actual closed-profile
inventory and content producer, then execs the generated command with no extracted
hook definitions crossing exec. Only supported declarations are baked. The same
frozen updater is execed on pending retry. Addon identity comes from its owner,
including File Browser's established `file-browser` key. Generated uninstall owns
command, alias and marker retirement; failed hooks retain them.

Repository libraries remain real, with fixture-only state/path mapping and an
app-model initialization suffix. HTTP, package, service, external installer and
Docker effects are models, not native app qualification. The generated install
pipeline tests the hook/baseline/marker contract, not the complete source bootstrap
or multi-command publication (covered by the producer-chain fixtures). Coolify's
external-installer release failure, Dokploy's release-transport failure and
Dockge's image-pull failure are distinct from GitHub checker tri-state coverage in
File Browser and CronMaster. Dokploy's existing quiet pipeline redirects its
downloaded script; its quiet retry proves transport/status only, not installer
execution. That application fix belongs to phase E.

Release-check addon members share the HTTP/archive effect model in
`tests/lib/runtime-hooks/addon-release.sh`, with app-owned declarations, setup
and consumer assertions in each discovered member. Their checker-error,
no-update and selected-tag cases run both STD modes through cold generated
commands. The HTTP model moves latest after the check to detect a second
unbound lookup. Package-manager effects and builds are modeled; real release
selection, archive/binary publication, markers, pending retention and frozen
retry remain inlined. The contribution-owned AST fixtures separately exercise
the bounded direct-call policy and explicitly show its dynamic/indirect limits.
Copyparty additionally covers stock/unset sources, a saved custom URL and binary
path, partial downloads, mode/owner/publication failures, old executable
retention and cold pending retry. Its custom-source assertions require no GitHub
request or managed-version claim and an explicit operator-managed version message.

Recovery cases declare the prior service state and complete runtime paths with
`runtime_hooks_recovery_setup`, then use `runtime_hooks_recovery_service` for
systemd/OpenRC effects. The shared failure observer requires a previously running,
intact/restored installation to be running again; initially stopped services stay
stopped. Every recovery start is independently checked against the old runtime's
bytes, links, modes and owners. Partial/unverified states and dependent-service
starts remain forbidden. Non-recovery cases retain the existing no-start check.
Harness negative controls cover missed recovery, unwanted starts and partial
publication; both addons cover failed recovery, stopped services and cold retry.

Standalone LXC fixtures retain their existing lifecycle and terminal result.
Aggregator controls exercise refusal and success paths.

## Frozen update menu

`maintenance-update-menu/fixture` exercises the actual core `msg_menu` through
cold LXC and addon update commands emitted by the shared bundle producer. The
fixture retains real display/read, initialization, error, maintenance-lock and
pending owners; it maps persistent state into its disk workspace and models only
unrelated installation/package/cache-cleanup effects. Both VERBOSE modes cover
silent first-tag selection (a nonnumeric tag), exact failure status 37, retained pending,
and successful fresh retry of the identical frozen bytes.

Interactive cases use `pty.fork` to give the child a real controlling terminal.
They wait for the actual prompt before sending a nondefault tag, empty input or
an invalid tag; a no-input case waits for the helper's unchanged 10-second timeout.
The hook captures selected stdout into a separate result file, so assertions
distinguish terminal title/descriptions/diagnostics from the exact returned tag
and continued execution. Owned children are reaped and descriptors closed, with
a finite overall wait guard rather than an execution-speed assertion.

The source-closure check discovers maintained callers, suppresses their bootstrap
transport for declaration extraction, and records actual callsites against the
normal runtime inventory's single helper owner. That source check supplements
the behavioral cold cases. Vaultwarden's release-selection member uses the real
menu with `PHS_SILENT=1` and keeps its existing component/pending/retry assertions.
Home Assistant's A5/A6 nondefault menu models remain scoped to installer-transport
coverage; they do not prove menu behavior. Podman's A8 default/native consumers
must use the real helper. Run this suite through the normal admitted guest
entrypoint below; source readback alone does not prove runtime closure.

## Normal guest entrypoint

`tests/run` is the public guest-local catalogue/admission/dispatch CLI. The
existing external VM owner retains lifecycle and pinned access. All builds,
tests and experiments run inside the explicitly assigned VM, never on a physical
host. An unavailable guest is a blocker, not a fallback route.

```bash
# Inside the admitted guest source directory, with context's disk TMPDIR set.
python3 -B tests/run --list
python3 -B tests/run --check --context "$CONTEXT" --suite workflow-entrypoints --mode fixture
python3 -B tests/run --run --context "$CONTEXT" --suite workflow-entrypoints --mode fixture
```

Context is versioned data, not shell policy: closed fields bind the target receipt,
DMI/MAC/root/workspace/disks, selected source bytes/modes/index/history,
operation scope/inputs/deadline/TMPDIR and exact nested resources. The trusted
outer route installs it root-owned/read-only outside source, under root-owned
nonsymlink ancestors without group/world writes. Fixtures cannot bless their own
facts. Deliver standalone history and explicitly intended new files; exclude
credentials, ignored files and host Git configuration. Archive source/context
revisions instead of silently refreshing admission.

### Target schemas and external-owner custody

Both context schemas have exactly `schema`, `target`, `source`, `operations` and
`protection`. Source/index/standalone-main-history, protected/input hashes,
operation scopes, run locks and every before-effect recheck are identical.
Unknown versions/kinds/fields and mixed target shapes refuse. No JSON field
selects commands, a native adapter or a cloud provider.

| # | Schema | Exact target fields |
|---|---|---|
| 1 | Integer `1` (legacy) | `name uuid mac receipt receipt_sha256 root_fs workspace_fs workspace disks` |
| 2 | Integer `2` | `name uuid mac receipt receipt_sha256 root_fs workspace_fs workspace kind work_volume mount ownership infrastructure_qualification` |

Schema1 retains its original exact `disks:{vda:<nonempty serial>,vdb:<nonempty
serial>}` checks against actual lsblk observations. Its target receipt remains
exactly `name uuid mac owner_receipt_sha256 readiness_sha256`. Those old hash
fields do not independently authenticate provenance/readiness: legacy admission
does not read their underlying documents. Existing publishers remain compatible.

Schema2 has exactly `kind:"attached-volume"`. It does not excuse empty serials
or invent a root-disk serial. Root/workspace filesystem records remain exactly
`{target,source,fstype,uuid}` and must match actual findmnt records. DMI UUID and
NIC MAC must match the guest. Additional fields are:

| # | Field | Closed shape and actual check |
|---|---|---|
| 1 | `work_volume` | `{device,serial,uuid}`: absolute device resolving to one whole block disk, real nonempty serial and ext4 UUID. lsblk NAME/TYPE/major:minor/serial/UUID/filesystem and block st_rdev must agree. |
| 2 | `mount` | `{fsroot,major_minor,device,inode}`: findmnt FSROOT and major:minor, plus integer workspace st_dev/st_ino. Workspace backing device must equal that exact block disk, not another device with an independently matching name. Root and work volume must differ. |
| 3 | `ownership` | `{path,sha256}`: actual root-custody read-only ownership attestation bytes, lowercase SHA256. |
| 4 | `infrastructure_qualification` | Same reference shape, to independently delivered qualification bytes, not a readiness placeholder. |

Schema2's read-only target receipt is exactly the target object without `receipt`
and `receipt_sha256`; its actual bytes must match receipt_sha256. Each referenced
attestation is read and hashed on every admission/recheck, with root-safe ancestry,
no symlink/hardlink, and no writable leaf. They are supplied by the trusted
external owner, never a fixture or the guest application blessing itself.

Ownership has exactly `schema kind project task droplet volume uuid mac
work_volume`. Its integer schema is1, kind is `ownership`, project/task are
nonempty strings, and its exact subobjects are:

```json
{
  "droplet": {"id": 123, "name": "project-task", "region": "region", "tags": ["owned-tag"]},
  "volume": {"id": "external-volume-id", "name": "work-volume-name", "attached_to": 123},
  "work_volume": {"device": "/dev/sda", "serial": "actual-serial", "uuid": "actual-ext4-uuid"}
}
```

Droplet ID is a positive integer; attached_to must equal it. Name must equal
project + `-` + task and the target name; tags are sorted, unique, nonempty.
UUID/MAC/work_volume must equal the target. Qualification has exactly `schema
kind status ownership_sha256 identity evidence`: integer schema1, kind
`infrastructure_qualification`, status `infrastructure-qualified`, exact ownership
document hash, and identity equal to the ownership object without schema/kind.
Evidence is a nonempty list of exactly `{label,sha256}` with unique labels and
lowercase SHA256s of independently reviewed pilot evidence. It asserts reviewed
infrastructure preconditions, never successful runner acceptance.

The external owner must first verify current control-plane ownership/tags and
exclusive volume attachment, then associate that volume with the guest's actual
device using provider device mapping and targeted instance metadata. A matching
name alone is insufficient. The owner delivers those independently verified
claims through trusted root custody. Hashing a guest's self-asserted API facts
does not authenticate them; the runner neither receives an API token nor queries
the cloud API. Admission is not full readiness. Publish the external readiness
receipt only after the required real consumer gates, with source/result hashes.

Schema2 workspace is a dedicated root-managed mount beneath
`/var/lib/scripts-underground/test-workflow-runs/<task>`. The owner may root-create
a separate task directory on a builder-owned work volume and bind only that
directory there, never over shared framework metadata. Source, history, custody
and separate operation runs/TMPDIR children live below this one pinned mount;
source and operation runs must not overlap. All path ancestors through the mount
are root-owned, nonsymlink and not group/world writable. A root child below a
builder-owned pathname alone is not custody: the root-managed bind pins the
object, checked by filesystem/device/inode/FSROOT each time. Use traversable
directory modes for real nonroot fixture consumers; do not inherit a private
umask accidentally. Do not chown the helper-owned volume root.

The task bind is not persistent infrastructure. Retire it only after jobs finish
and evidence is externally preserved, without force/lazy unmount. Contexts then
fail closed until a verified remount of the pinned object. A completed readiness
receipt records qualification, not a promise that the task bind remains active.
Cloud lifecycle helpers may unmount alternate device mounts: do not invoke them
while a task bind is active. Existing pinned SSH/read-only status remain usable.

| # | Registry class | Consumer / permission boundary |
|---|---|---|
| 1 | Guest/native-root fixture | Original assertions, private mounts and recording package/pct models retain their owners; public runner admits invocation. |
| 2 | Native unit | Shared admission plus original L2_NATIVE_FIXTURES token, unique units and verified removal. |
| 3 | Live release/runtime | Actual releases/executables; mutable runtime/profile/cache/completion and application roots live in an owned nested runtime fixture. |
| 4 | Nested install/bundle | Exact absent CTID, unpredictable tag/MAC/name, topology/resources and immutable creation/current receipts; candidate-only publisher. |
| 5 | Installed probe/browser | Trusted creation/transition lineage and actual current namespace/root/source; stronger application protection remains required. |
| 6 | Contribution | Registered Go/catalogue/logo/contribution surfaces; generated changes need output projections and re-admission. |

`tests/run --list` shows the current public suites and modes. The
`workflow-entrypoints` fixture checks that the shell suite paths match the
registry and that each registered suite/mode selects fixed source argv exactly
once. Listing a row is not runtime proof. Unknown suite/mode/options refuse.
The template-lock `--model` and `--worker` helpers are fixture-internal, invoked only
by their original owning suite; neither is a public mode or named command input.
Effecting direct entrypoints require SU_TEST_CONTEXT
before scratch or framework imports. SU_TEST_GUARD_ONLY=1 checks only admission,
including scope prerequisites, never full application acceptance. Runtime setup
and installed probes require checked outer delegation; an inside-CT flag is
insufficient. Native Globnotes retains its strong manifest/protection/floors.

For Proxmox MCP, run the fixture helpers in CT 811 with disk-backed `TMPDIR`:
`python3 -B tests/proxmox-mcp.test.py InstallerHelpersTest`. The native installer
lifecycle runs only in a disposable admitted VM with the whole built website in `_site`,
Node with `services/mcp` dependencies installed, and systemd:
`python3 -B tests/run --run --context "$CONTEXT" --suite proxmox-mcp --mode native-unit`.
It uses real systemd and celld with a `pveversion` fixture; direct Python use
of the native class requires the same context and native authorization token.

`test_context.py` owns admission/locks/receipts; `test_pve.py` supplies typed local
native effects and a private command-shadow namespace around the unchanged
framework. IDs/storage fallback outside scope refuse before native mutation.
`test_registry.execution_policy` owns execution routing and public/direct phases
for every suite/mode. Codeberg `live`, for example, is an owned-runtime operation
even though its stable context role remains `live`. Public run/check perform
read-only native absence or current-lineage admission before locks, scratch or
listeners. Direct runtime consumers require sealed inner delegation; a bundle's
direct publisher consumer instead requires existing lineage and publisher birth.
IDs, bridge/address, storage/VG/pool and resource requests come from independently
installed context data and are checked against actual guest facts and capacity;
campaign IDs/topology are not repository defaults. Native creation tags must be
fresh unpredictable tokens. Failure handling uses bounded graceful `pct shutdown
--timeout 60 --forceStop 0` with direct stopped-state proof, never forced fallback.
Actual native children use umask022 while evidence remains private.
Failed runs stop only verified-owned resources and preserve config/volumes/status;
successful runs retire exact-owned resources after evidence. Failed stop never
authorizes destroy. Cookies, credentials and logs use private disk scratch.

Successful native consumers now stop at an enforced preservation barrier:
exit75 with `awaiting-external-preservation` means consumer0, stopped owned CT,
and **pending**, not a passing complete workflow. Run/creation/source-transition/
result/config/LV and declared evidence hashes are sealed in the pending receipt.
The trusted external custody actor copies and verifies actual off-guest bytes,
sizes and SHA256, retains its manifest, then installs the matching read-only
acknowledgement beneath independently root-owned safe ancestry outside source.
The guest application does not issue its own acknowledgement. Missing/stale/wrong
or unsafe acknowledgement cannot reach destroy. Finalization rechecks identity,
config, source and declared evidence immediately before exact retirement.

`preservation_contract.py` owns the shared, value-only pending-binding and
acknowledgement/manifest checks. Callers supply decoded documents, independently
observed expected facts, the original pending file's byte hash/size/path, and an
observation time. Creation and manifest hashes retain the existing sorted-key
JSON encoding; pending hashes cover the original bytes, not reserialized JSON.
The manifest's 60-second future-clock allowance is transport tolerance.

`NestedOwner` retains custody reads, evidence-file readback, stopped/current
identity observations and before-effect rechecks. Data validation alone proves
neither custody nor resource liveness, and grants no publication or retirement
authority. Offline readers may reuse the data checks after retirement without
calling the live owner; original consumer/transition/finalization composition
remains their separate responsibility. `result` and `transition_sha256` must be
present in the pending binding, but this extraction adds no equality check on
their values. `workflow-ownership/fixture` exercises pure/live document parity,
I/O tripwires and lifecycle refusal/order with its recording native adapter;
these cases are not native PVE proof.

```bash
# Inside the assigned guest, using the same independently admitted context:
python3 -B tests/run --run --supervise --deadline 1300 --context "$CONTEXT" --suite <suite> --mode <mode>
python3 -B tests/run --status <run-id> --context "$CONTEXT" --suite <suite> --mode <mode>
# Only after the external actor has verified/copied and installed the bound ack:
python3 -B tests/run --finalize <exact-run-directory-name> --context "$CONTEXT" --suite <suite> --mode <mode>
```

Guest supervision is finite and single-instance with owned cwd/TMPDIR/job lock,
private logs and source/context/PID receipts. It owns no outer VM lifecycle.
Status separates the consumer, preservation and retirement outcomes; the original
supervisor's75 pending result is retained even after explicit finalization0.
Original failed source and creation/failure records remain immutable. Existing
installed probes and bundle publisher consumers use their declared creation
lineage. Unregistered recovery options refuse before admission or effects.

### Existing test inputs

An operation may include `parameters`, a closed object selected by suite/mode in
`test_registry.INPUT_BINDINGS`. Omission means the original optional defaults;
missing required fields refuse at `--check`, before a Run, lock or consumer.
Values are literal argv elements or the fixed test-process environment key below.
They are separate from the framework's receiving-export allowset. Caller argv,
environment maps, PATH, BASH_ENV, loader variables and credentials are not inputs.

| # | Suite / modes | Named parameters -> consumer |
|---|---|---|
| 1 | maintenance-globnotes / all | Optional `subject` file -> positional subject (or one Python syntax source) |
| 2 | maintenance-template-lock / baseline, review-baseline, pty-baseline | Required `baseline` file -> second positional argument |
| 3 | maintenance-update-lock / baseline, review-baseline, ui-no-detach | Required `baseline` tree for the first two modes, file for ui-no-detach; `alpine_busybox` executable in every mode -> ALPINE_BUSYBOX |
| 4 | maintenance-receiver-portability, maintenance-replacement-review / fixture | `alpine_busybox` executable -> ALPINE_BUSYBOX |
| 5 | maintenance-gpg-key / fixture | `gpg_fixture` file -> GPG_FIXTURE |
| 6 | maintenance-app-compat / fixture | `apprise_asset`, `apprise_supervisor` files and `apprise_asset_path` normalized relative path -> APPRISE_ASSET_FIXTURE, APPRISE_SUPERVISOR_FIXTURE, APPRISE_ASSET_PATH |
| 7 | maintenance-runtime-hooks, maintenance-paperless-format-source, maintenance-build-hooks / fixture | `maintenance_references` tree -> MAINTENANCE_REFERENCES |
| 8 | maintenance-node24-vite, maintenance-build-hooks / fixture | `runtime_extra_references` tree -> RUNTIME_EXTRA_REFERENCES |
| 9 | maintenance-node24-vite, maintenance-build-hooks, maintenance-immich / fixture | `runtime_node` executable -> RUNTIME_NODE; node24-vite additionally requires `runtime_npm` file -> RUNTIME_NPM |
| 10 | maintenance-webtrees, maintenance-zigbee2mqtt, maintenance-immich / fixture | `maintenance_next_references` tree -> MAINTENANCE_NEXT_REFERENCES; webtrees additionally requires `maintenance_caddy` executable -> MAINTENANCE_CADDY |
| 11 | maintenance-replacement-review / fixture | Optional `replacement_tools` file, `large_size` integer, `budget_workspace` path, `budget_bytes` integer -> REPLACEMENT_TOOLS, REPLACEMENT_LARGE_SIZE, REPLACEMENT_TASK_WORKSPACE, REPLACEMENT_TASK_BUDGET_BYTES |
| 12 | maintenance-lazylibrarian-native / bundle | Required `lazylibrarian_fixture` tree of immutable first-party source/Git and uv/Python archives -> app-owned outer consumer reads the checked LAZYLIBRARIAN_FIXTURE binding |
| 13 | maintenance-tubearchivist / native-unit | `ta_native_fixtures` tree with `nginx`, `usr/bin/node` and a built BgUtil in `opt/ta-bgutil/server` -> TA_NATIVE_FIXTURES |

All other registered modes have an empty named-input contract. File/executable
values are `{ "path": "/absolute/guest/file", "sha256": "<64 lowercase hex>" }`.
External references require root-owned safe nonsymlink ancestry; source files
already have admitted source custody. Executables must have executable mode.
Tree values use the same reference shape, pointing to root-custody JSON with
exactly `root` and `files`. `root` is an absolute guest workspace directory;
`files` is its complete sorted projection of `{path, kind:"file", mode, sha256}`
rows (relative paths, integer Unix modes). Extra/missing/changed files refuse.
The selected manifest and member bytes are included at native preservation.

Integers must be positive, at most 2^63-1; `large_size` is at most 1000000. A size
of at least 10000 also requires both budget fields. `budget_workspace` must be
inside the operation's run root and contain its disk TMPDIR; the original suite
still enforces actual disk usage, reserve and fixture-peak admission. No budget
is inferred from available free space.

For example, independently admit a GPG operation with
`"parameters":{"gpg_fixture":{"path":"/var/lib/scripts-underground/inputs/public-key.gpg","sha256":"<actual SHA256>"}}`,
then run `python3 -B tests/run --run --context "$CONTEXT" --suite maintenance-gpg-key --mode fixture`.
For a preserved template subject, admit `parameters.baseline` with the actual
file path/hash, then use `--suite maintenance-template-lock --mode review-baseline`.
The public CLI never takes the baseline path as an extra command-line argument.

### Where the inputs come from

`python3 -B tests/guest-suites/inputs.py <new directory>` downloads every input the suites require in their first mode and writes `<directory>/parameters.json`: suite name -> `parameters`. Run it as root on x86_64 with git and dpkg-deb, in a directory inside the target workspace. `tests/guest-suites/inputs.json` pins each public source by version or commit and by SHA256. Three inputs are made locally: pnpm's report of a stale lockfile is recorded from a real run of the pinned pnpm, the LazyLibrarian fixture is packed from its pinned commit, uv and Python, and the Tube Archivist tree gets a BgUtil that npm builds from its pinned commit and lockfile.

With `--hooks` it only makes what `tests/runtime-hooks/` reads, and the directory itself is `MAINTENANCE_REFERENCES`. `tests/ci hooks` does this itself.

To move a pin, change the version, commit or URL and the SHA256 together, and check the suite that reads it.

## Focused maintenance contracts

`maintenance-addon-writer/fixture` includes the repository-backed addon producer
chain: source footer, real bootstrap shim and framework modules, install hooks,
shared inventory fetches, local command publication, marker and a cold update
alias with a nondefault saved setting. Missing-library transport fails before
command/marker publication. Transport, CT admission and package commands are
models; module names and bytes come from the actual repository. Private mounts
isolate aliases and maintenance state. This fixture does not prove a native app.

`maintenance-runtime-hooks/fixture` also runs `tests/lib/mysql-repo.fixture.sh`,
`tests/lib/mysql-db.fixture.sh` and `tests/lib/fleet-mysql.fixture.sh`. The repository
fixture runs the actual `manage_tool_repository mysql` branch in a private `/etc/apt`
(deb822 content, Debian suite and component selection, stale-file cleanup, refusal
and failure statuses under plain and conditional callers); key transport, the
fallback-suite probe and dpkg are models and no APT signature is claimed. It also
witnesses that the actual `setup_mysql` call site and the standalone `mysql.sh` install
hook fetch the renewed `RPM-GPG-KEY-mysql-2025`; the rest of the standalone installer is
not validated by it, and keys already cached on installed systems are not migrated. The first executes the actual `setup_mysql_db`
with the real `silent` wrapper in cold shells (plain, conditional and errexit callers,
both `$STD` modes, with and without pipefail), checking input refusal, the checked
entropy path, SQL text for supplied/generated passwords and wildcard-bearing names,
failure propagation, append-only credentials and same-shell/child exports. The second
uses the real Fleet hooks, writer and inlined `tools.func`: one password in the
credentials file, `.env` and the migration process, failure before consumer effects,
and an updater that never provisions. `mysql`, packages, release deployment, systemd,
HTTP and the Fleet binary are models; SQL parsing, grants, account selection and Fleet
operation need a real server and are not claimed.

`migration-dragonfly/fixture` executes actual cold-generated install/update bundles
and the release helper with modeled package, HTTP and systemd boundaries. It
observes the real runtime-file startup gate, partial preparation/retry, unchanged
password/data/config/drop-ins, architecture-specific assets, confold and pending
retry. Native OpenSSL generates successful credentials; failed, partial, empty,
diagnostic and invalid-shaped producer outputs cannot enter configuration or
release the runtime gate. Framework-function doubles must exist in the candidate
framework; external command models are explicitly identified. The package CLI
model uses the captured v2.1 amd64 ELF's 274-flag inventory, not unlinked source
facilities. Bad static help and unsupported configured flags cannot release the
runtime gate or expose configuration values in logs. ARM cases model the selector,
not native ARM CLI execution. It does not prove native systemd isolation or
Dragonfly operation.

`migration-dragonfly-native/live-runtime` runs the published Debian package and
vendor nonroot service inside the generic typed runtime CT owner. It observes
authenticated binary RESP SET/GET, unauthenticated refusal, snapshots and cold
restart, normal no-op update and forced same-version reinstall, retained private
configuration and operator data/drop-in metadata. Runtime inspection checks dfly,
disk-backed temporary paths and effective read-only disconnected temporary mounts
without writing into them. It does not claim a release-version transition, native
ARM execution or the queue prototype absent from the selected server. Native records/logs travel
in the existing owner's evidence and require external preservation before retirement.

`maintenance-package-force/fixture` executes actual GitHub, Codeberg, GitLab and
URL `.deb` adapters with native APT/dpkg in private mount/PID/network namespaces
and disk-backed chroots. Native dpkg-deb builds a dependency-free package with an
executable, conffile and postinst counter. Checks observe actual unpack/repair,
executable output, same-version unforced no-op, forced fresh installs, conffile/
operator-data preservation, caller-specific options/environment, fallback and
native maintainer-script failures, statuses and release-marker publication.
Forge/DNS responses and UI are modeled; package commands normally exec the real
installed tools. Explicit failure controls are labeled. Outer package/config/
log/service/CT file bytes and metadata must be identical before/after. This is
private package-root proof, not a deployed application or native CT acceptance.

`maintenance-cron-update/fixture` runs the actual cron manager through its menu,
review and Add/Update/Run/Remove paths, then cold-executes the installed generated
worker. Native private mounts/chroot isolate config, executable and log bytes;
recording PVE, package and crontab executables model target state and failures.
Assertions observe package outcomes, exclusions/templates, distro dispatch,
exact statuses, continuation, checked start/graceful restoration and preserved
operator state on refusal/publication failure. No real CT or OS package upgrade
is performed, and this does not establish whole-container production upgrades.
Newly started-target cases observe configured metadata retries before a single
upgrade, exhaustion/restoration/continuation and missing safe-timeout refusal.
Post-start-only status-query errors also reach the shared restoration path,
with no metadata/upgrade effects and original-error retention if shutdown fails.
The actual generated worker requests 120-second metadata attempts and a 5-second
KILL grace (three attempts plus retry waits: 385 seconds, excluding transport
startup). Only the named hanging deadline fixtures explicitly substitute native
1-second TERM/1-second KILL arguments, retaining real GNU group/status/descendant
checks without claiming a measured 120-second wait. A separate unscaled real
23-second metadata case completes in one attempt followed by one upgrade; the
old 20-second budget fails it. Package/repository and PVE boundaries stay models.

`filebrowser-retry-install/fixture` also exercises Filebrowser and Qui through
their actual cold-generated update commands and current pending/maintenance
owner. Native archive extraction and executable/marker publication cover partial
install, final rename and marker rename failures, followed by ordinary retry in
quiet and verbose modes. Checks read final executable bytes/mode, marker, pending
state and modeled service outcome; Qui's start model executes the new file.
Release transport and service control are models, not native app acceptance.

`wanderer-plugin-dirs/fixture` retains the original directory controls and runs
the actual cold-generated updater with native plugin archives, manifests, files,
modes and markers. It checks stable plugin ID rather than display name, the
released WASM entrypoint, nonempty regular payloads, link refusal, independent
plugin selection after a main update, optional warnings and ordinary retry.
Protected configuration and unaffected sibling publication identity are read
back. Network, application builds and services are models; final modeled app
service state is checked, but WASM execution and full Wanderer operation are not.

`maintenance-current-hardening/fixture` runs Endurain, Invidious, Keycloak,
CronMaster and Autocaliweb through their actual frozen generated update commands.
Native release archives, checked replacement, backup files, configuration modes,
markers and SQLite settings are observed after failure and ordinary pending retry.
It covers checker failures, selected-release races/substitution, build/download
failures, Keycloak provider copies, invalid companion payloads and nondefault
baked addon configuration. Both modeled Invidious services must finish running,
and its start model executes the final companion fixture. Network, package/build
tools and service control are models, not full application acceptance.

`maintenance-kosmozoo-current/fixture` executes cold install/update bundles with
real files, ELF processes, private root/mount/PID fixtures and kernel maintenance
ownership. Release transport/version text, apt and service control are explicitly
modeled. It checks normalized bare hosts, bounded decimal ports (including extreme
lengths), duplicate/control refusal, folder-before-start admission, protected
operator/state/cache/mount metadata, activation recovery and six concurrent-owner
schedules. Root administrative files and non-root runtime credentials are distinct:
real UID/GID/group processes and filesystem access cover runtime-private ownership,
denied ancestry and stable-lock refusal. Same-selected-release SHA256SUMS controls
cover missing, malformed, duplicate, wrong-filename, mismatched and substituted
metadata. The existing 24 seed, 18 lifecycle and 89 ownership assertions remain. It does
not execute the historical fixed-ID Kosmozoo campaign.

`maintenance-kosmozoo-native/live-runtime` uses the existing generic runtime CT
owner, candidate publisher and sealed direct delegation. It creates no outer
network or lifecycle owner. Its cold-generated native install/update bundles run
the actual published ELF/service. The consumer checks local image bytes/SHA256,
saved judgment/settings in HTTP and SQLite/files/cache, runtime/private identity,
operator overrides, restart and an explicit same-version no-op update. Native
v0.4.1 acceptance also requires the selected executable SHA256, real non-root
port80 binding with only the systemd bind capability, disk TMPDIR SQLite executable
mapping, matching-Origin saves, foreign-Origin403 without mutation and origin-less
API saves. These assertions are not established by the modeled fixture. Native
logs/records are included in the owner-recorded stdout for external preservation.
Guard-only or syntax evidence proves admission/load only; the full native consumer
must succeed on the final combined source before native acceptance is claimed.

`maintenance-runtime-hooks/fixture` also invokes its private LazyLibrarian venv
fixture. The assigned guest needs real `uv` and `python3.12` on PATH, staged by
its owner before the offline run. Actual cold install/update hooks create the
`venv` directory with no VIRTUAL_ENV, CONDA_PREFIX or discoverable `.venv`, build
and install a tiny owned dependency-free package, then run the generated unit's
ExecStart interpreter. Assertions observe Python3.12, the app venv prefix,
installed site-packages import and changed package after update; the existing
interpreter/unit remain unchanged and the outer interpreters stay uncontaminated.
OS packages, source clone/pull, setup_uv provisioning and systemctl are models.
This does not run LazyLibrarian itself or prove actual systemd service behavior.

The same runtime-hook suite also executes the exact marked operator block from
`docs/lazylibrarian-private-config.md` through a shared strict extractor. Private
mount/PID fixtures observe native files, descriptor-pinned chmod, ACLs, modes,
bytes and inode ownership, refusal before effects, publication/race/failure and
ordinary retry. Systemctl is explicitly modeled; this is not native app proof.
All original runtime-hook and real venv/package/interpreter assertions remain.

Its private Readarr fixture executes cold hooks, the actual release helper and
writer-generated APT-only updater with immutable, actual official GNU
v0.4.18.2805 x64/arm64 archives in `maintenance_references/readarr/`. Real SHA256,
tar and extracted ELF headers cover both STD modes, owned-stage cleanup, caller
traps, corruption before extraction, failed download/extraction and unsupported
architectures. Transport, architecture detection, packages and systemctl are
models. This does not execute Readarr or qualify native ARM or metadata service
behavior. The old-code RED maps only its forbidden temporary literals to disk.
Actual writer-generated install cases also consume the source-declared receiver
directory with absent/foreign creator TMPDIR, preserve explicit disk overrides,
and refuse invalid receivers before library/package/download/service effects.

`maintenance-lazylibrarian-native/bundle` uses the existing outer runtime owner,
publisher and typed pct broker. It qualifies receiver strace attach/thread/path/
open-exit-delay behavior before installation, executes actual cold hooks and the
native root service, and runs the extracted guide against legacy default and
explicit custom config paths. Native API saves observe .new0600 before open
returns, two backup rotations, harmless setting and in-CT-only key equality.
Startup pre-load creation, detached ordinary saves, service restart, actual owned
CT stop/start, root data/UI/API, a writer-open failure/retry, operator override
refusal and the unchanged cold updater retain separate assertions. Input archives
explicitly bind first-party commit8b6ba44398f6c74c4dd29b13dc2047b771e27488,
uv0.13.7 and Python3.12.16. Controlled Git transport proves a same-commit update,
not a product pin, detached-pin preservation or release transition. No raw config,
key/key digest, environment dump or app log is exported. This does not qualify
metadata providers, downloading or shared-media access. Native pending75 requires
independent external redacted-byte custody and ACK/public finalize as above.

These plain Bash tests run inside an isolated Linux VM with an existing writable
disk-backed `TMPDIR`; the guest's `/tmp`/tmpfs is not a fixture destination.
Native bind-fixture modes require root and a private mount namespace. Set TMPDIR
inside the admitted project workspace before launching a test. Use the registered
fixture route described above.

The maintenance-silent NVIDIA child fixture executes the manual
hardware tool's real startup, dispatch and helper bodies. It covers checked
versions/consent, sparse device minors, selection refusal, device metadata,
idempotent active config and truthful partial/reboot reporting. Installed native
PVE parsing/serialization and config locking execute only after private binds
cover `/etc/pve` and `/run/lock/lxc`. NVIDIA CLI/dialog outputs, CFS version/IPC and
publication faults are models; private character nodes are never opened. Native
roundtrips retain foreign pairs, pending and snapshots, and refuse parser-discarded
or serializer-lost data before publication. This proves private config consumers,
not physical GPU operation, real pmxcfs writes or PVE 8 runtime compatibility.
One real operator-input path runs the actual feature/container prompts with sparse
NVIDIA nodes and modeled pct list. Stateful reboot controls preserve stopped CTs,
require positively running status, and observe the modeled reboot effect rather
than only its request. A private space/glob TMPDIR canary preserves existing
lookalikes, checks that startup adds no scratch artifacts, and traces the actual
framework spinner EXIT cleanup without replacing it.
Independent device-policy cases cover the identical source-characterized LXC
5/6/7 core model, global resets, effective grant reuse, already-permitted denylist,
opposite-key/access-order and combined-mask denials, other-minor preservation,
nested/repeated includes, include/controller clears, commuting and conflicting
directory orders, nonregular/unreadable/changing dependencies and readback races.
They distinguish controller clears from later program resets, cover native octal
and whitespace parsing, optional absent directories, symlink includes and invalid
directory members, and retain explicit source-version/model boundaries.
Explicit expected outcomes and resulting active configuration are checked; the
production validator is not its own oracle. Version/controller and CFS boundaries
are models around installed native PVE parsing/serialization, not PVE 8 runtime or
kernel BPF execution. Optional NVIDIA load/API/probe failures and successful
Intel/AMD passthrough followed by returned tool failure exercise real caller paths.
The shared GPU-contract child additionally executes actual Intel/AMD provider
bodies and the common native config owner. Only hardware availability and lower
pct/package effects are modeled; child shell payloads run with private /etc/apt
and fake package/group executables. Native active readback, snapshot placement,
idempotency, actual KFD metadata, config publication failures, typed OS errors,
setup/update/install and required/optional group outcomes reach the consumer.
Real-provider main cases verify retained config plus partial/no-reboot reporting,
and common-owner load failures stop selected GPUs without blocking USB.
Pending lxc/devN changes and native deletion forms refuse before publication;
unrelated pending and proven logical/default no-ops are preserved.
Intel source cases execute the actual provider and native APT parser, index-target
and simulated resolver against tiny file-backed archives. The archive catalogues
and package effects are explicit models, not a claim of native Debian/Ubuntu tool
installation. Deb822-only and legacy Debian/Ubuntu cases observe required component
requests at native consumers, including disabled/folded entries, source options,
operator-owned fragments, uid/gid/mode/xattr preservation and sufficient-source
no-ops. Missing legacy files are valid; unreadable/malformed/concurrently edited
sources and unavailable unchanged package requirements remain real error paths.
Publication cases execute the same provider with native symlink/chain and
hardlink no-op/edit inputs. Only native publication boundaries are modeled for late
in-place, replacement, new-path and already-open-original-inode edits. Consumers
observe retained operator bytes/recovery inodes and no install after uncertainty;
special/missing targets refuse without content I/O. A first-success/second-transient
refresh model verifies both strict update options and no stale-index install.
Atomic publication cases use the real renameat2 exchange on private files, with
boundary scheduling for an independent file/native-APT reader, SIGKILL and normal
publisher exit. Ordinary and alias consumers see complete old/new live paths and
retained displaced inodes, with an intent locator before abrupt death. Native
unsupported-syscall/flags refusals and modeled unknown ABI leave the live original
unchanged; no unlink/rename-gap fallback is admitted.
Activation cases distinguish an empty native list (no attached device program)
from nonempty ineffectual entries and compare directory orders across that
boundary. Source references are LXC 5/6/7 `cgfsng_devices_activate`, `parse.c`
CR/LF/first-NUL iteration and `confile.c`/`string_utils.c` space/tab trimming.
Byte-preserving controls cover included lexer payloads and rendered active-pair
injection, plus structured devN deny-write on selected/other minors versus
already-configured write. Reset/clear cases assert unchanged device directives
while still observing the native mount consumer.
The denylist counterpart admits empty/ineffectual directory orders with mounts
only. A separate fake component emits non-prefix private code plus owned data;
the real caller consumes it through `nvidia_helper_contents`. Missing/failed/
early-exit/empty/partial emission controls retain stale-public protection and
selected-API refusals while unrelated features continue.

The maintenance-silent source-identity fixture executes actual literal LXC
footers, the bootstrap entry, initial/repair preparation, checked bundle writer
and data-only batch reader. It observes llama-cpp/netvisor/scanopy source lookups
and 4/2/4 CPU requirements independently of their unchanged namespaces. Missing,
duplicate and malformed modern identity uses unknown-requirements consent without
guessed fetches; No/empty/EOF prevents software effects. Ambient/default identity
cannot replace the producer tuple. Writer tests inject checked identity printf
failure in plain and conditional callers and retain prior command bytes/modes.
Go policy tests cover all maintained LXC producers, including absent footers and
orphan-generator fixtures. PVE/network/app effects remain modeled; native locking
uses the separate actual BusyBox/kernel gate.

The maintained Actual Budget hook is also generated through its actual footer,
initial/repair preparation and cold update runner. Real requirement fields and
consent gate modeled package/release/service effects; equal/enough, short CPU/RAM,
missing/invalid/zero values, explicit input, mutated defaults/menus and poisoned
ambient fields are observed with unchanged app configuration. Writer CPU/RAM printf
faults preserve prior command bytes/mode. Whole-batch recovery controls fail each
stop/config/storage/restore/start stage under ordinary, prior-75 and prior-admission
outcomes and assert the exact effect frontier. These remain labeled models for
PVE/package/service operations; they do not claim a native app installation.
The actual Alpine-Grafana hook, which has no resource-helper call, exercises the
same central admission before package/service effects. Actual Budget's repeated
helper call observes exactly one unchanged-input prompt. Native owner controls
cover busy75 before probes, exact tuple changes, failed queries, set-a/import
poison, independent invocations and refusal before pending/FORCE/cleanup.

| # | Test | Actual outcome and modeled boundary |
|---|---|---|
| 1 | `maintenance-silent.test.sh` | Actual core/error helpers: same-shell effects, exact handled/fatal statuses, retry, quiet log bytes, pipeline semantics, options and ERR restoration (including command mutation); spinner UI only is stubbed. Cold generated update/header consumers and native clear use real PTY/non-TTY/TERM controls. Actual resource consent owner, fatal direct adapter, cold bundle and whole-batch paths cover sufficient/short/unknown requirements, yes/no/empty/EOF, failed probes, owned-start cleanup, remaining-target choice and updater 75/0/failure. Whole-batch fatal backup/restore/update combinations observe prior 75 and first-admission priority in both orders, exact abort frontier and no extra reboot/cleanup of protected targets. Exact persisted configuration and zero setters are checked, with software effects observed only after consent; real PTY prompts also pause before effects. Current/legacy detector data is never executed. PVE/network/package/lifecycle boundaries are modeled; this does not establish native app acceptance. |
| 2 | `maintenance-cleanup.test.sh` | Default filesystem-literal model supports safe RED; `--native` uses original cleanup helpers with private disk-backed root/cache/state binds and the maintenance namespace literal mapped to its owned fixture. Actual cache bytes/pending/exit outcomes; package/language executables are modeled, not real package removal |
| 3 | `maintenance-temp-root.test.sh` | Default literal-path instrumentation supports safe RED; `--native` executes unmodified temp/cache/bundle/API helpers. Curl/pct and final addon-destination writing are modeled; fetched/delivered bytes and owned-stage cleanup are actual files |
| 4 | `maintenance-build-temp.test.sh` | Actual normal/retry preparation fragments and bundle assembler, executed receiver environment/path/mode and failed-preparation boundary; pct/OS hooks are modeled. `--baseline` reads immutable5914963 history and instruments its old paths for the intended negative control |
| 5 | `maintenance-bundle-bootstrap.test.sh` | Actual install bootstrap and error/cleanup consumer against modeled deployed-baseline network responses; mapped filesystem literals. Verifies already inlined handlers are not refetched/replaced |
| 6 | `maintenance-consumers.test.sh` | Actual Aria2 update and generated MQTTX uninstall: failed required commands retain status/pending or installed markers and never claim success in either STD mode. Filesystem literals and external executables are modeled |
| 7 | `maintenance-receiving-context.test.sh` | Actual install/update/uninstall preludes: missing/recreated shared sticky receiving directories before first library write, existing metadata, default, invalid paths, receiver-only symlink validation and mkdir failure. Tiny framework libraries and pct are models |
| 8 | `maintenance-retry-preservation.test.sh` | Actual recovery menu and repair branch under DEV_MODE_KEEP=false: failed receiver/bundle/alias preparation preserves exact status and never re-enters destructive prompts or executes stale bytes. Recording pct model; no CT mutation |
| 9 | `maintenance-bundle-writer.test.sh` | Actual writer in conditional and plain callers: allocation/read/missing-cache/context/hook/write failures plus partial-push/mode/rename faults, owned sender/receiver stage removal, previous command bytes/mode preservation and no partial publication; real ENOSPC sink, modeled pct |
| 10 | `maintenance-uninstall.test.sh` | Actual Dockge hook/addon bundle and LXC uninstall owner, failed commands/returns in both STD modes, preserved data/commands/marker, actual ERR log/status and owned spinner stop through a guest PTY. Docker and prerequisite APIs are modeled; no host UI claim |
| 11 | `maintenance-receiver-portability.test.sh` | Extracted actual Alpine BusyBox via ALPINE_BUSYBOX, portable path/symlink behavior, real nonroot child tempfile creation in a private disk-backed mount fixture; existing agent workspace stays private |
| 12 | `maintenance-addon-writer.test.sh` | Actual conditional addon producer/publication, cat/missing/context/ENOSPC/mode/link/rename failure status, unchanged previous valid bytes/mode, owned-stage removal and successful executable output |
| 13 | `maintenance-nodejs.test.sh` | Actual setup/key/cache helper files and order, deleted cwd, same-major refresh, warning and existing pins in both STD modes. Package/network/crypto commands modeled in private disk mounts |
| 14 | `maintenance-uv-range.test.sh` | Actual shared reader/setup/cache/install consumer: exact/override/AND/compatible bounds, exclusions, failed/unsupported/no-match outcomes. Downloaded uv artifacts and external responses are modeled; extraction/executable bytes are real |
| 15 | `maintenance-release-metadata.test.sh` | Actual deploy/older selection/public getter/IGC consumer: checked producer/JSON, two independent repositories, selected older metadata across the optional subshell, stale clearing, requested-asset refusal and token recovery reaching archive download. Responses/artifacts modeled |
| 16 | `maintenance-prefix-arch.test.sh` | Actual getter/checker/deployer/source bytes, default/pin/force/raw-tag behavior, stable prefix, explicit architecture aliases and shared cold Radarr/Prowlarr/Lidarr install/update plus writer-generated updater on x64/arm64, including case-specific release keys, dependencies, CLEAN_INSTALL (Lidarr has no override) and unchanged dpkg defaults. Responses/artifacts, package/service effects and detection commands modeled |
| 17 | `maintenance-release-boundaries.test.sh` | Actual checker/source deployer, empty/prerelease-only fallback, missing pins, first older asset within15 releases, refusal of ancient/partial/malformed selection, real owned-spinner/log/status outcomes through a PTY. HTTP/Git producers modeled |
| 18 | `maintenance-gpg-key.test.sh` | Real GPG invalid/truncated input and native nonroot key reader, old bytes/mode/owner retained across failures, private stage cleanup and apt-readable fresh key. Checks bounded/redacted final causes, retry recovery/exhaustion and actual quiet/verbose framework log consumers. Requires a valid public key in GPG_FIXTURE; curl and write/mode/owner/rename faults modeled |
| 19 | `maintenance-service-uninstall.test.sh` | Actual init helper, Actual Budget exporter/AdGuard/phpMyAdmin/Netvisor hooks and generated addon/LXC owners in both STD modes. Absent/stopped/disabled reruns, query/control failure statuses, retained real files/commands/markers, all22 caller adoption and unchanged existing helpers/other8 hooks. systemd257/OpenRC0.62 external commands are source-characterized models |
| 20 | `maintenance-service-systemd.test.sh` | Native installed systemd and actual AdGuard hook: absent/stopped/disabled outcomes, refused stop, denied disable and unavailable-manager query. Requires explicit L2_NATIVE_FIXTURES=owned-maintenance-vm; installs only uniquely named owned unit fixtures and verifies their removal. No full app install and no native OpenRC claim |
| 21 | `maintenance-keep.test.sh` | Real filesystem/source/archive replacement: nested/hidden/missing keeps, default/ancestor collisions, links, native nested bind mounts including spaces, bad paths before effects, root/source metadata, preparation/move/copy/restore failures and retry; ten real provider paths with modeled network producers. Existing GitLab metadata literal is disk-mapped for its fixture |
| 22 | `maintenance-app-preservation.test.sh` | Actual CLIProxyAPI/Sure/PrivateBin/ByteStash hooks, release helper and pending-update owner in both STD modes; real config/uploads/current+legacy data, identity/metadata, copy/build failure and forced retry, missing critical config, existing unit settings and fresh ByteStash override/metadata checks. Downloads/builds/runtime/service commands modeled; implicit /opt defaults isolated by private bind fixtures |
| 23 | `maintenance-service-edges.test.sh` | Actual helper, source-characterized boundary models: retained failed/running tombstones, bad/empty fields versus malformed/failed queries, exact control errors, caller output named state, all OpenRC runlevels and reserved local namespace |
| 24 | `maintenance-service-edge-native.test.sh` | Native installed systemd removed-file active/failed and broken-setting states, actual stop outcome and caller output in both STD modes; explicitly authorized uniquely owned fixtures removed afterward |
| 25 | `maintenance-app-compat.test.sh` | Actual OneDev/Apprise/Pelican/Sonarr/Wiki.js/Gluetun hooks, release/Go helpers and update owner. Native file/config and PHP Dotenv parsing, actual first/repeated CSS HTTP consumer, old/new units, architecture/line selection, SQLite conditional behavior and selected-source Go/pin outcomes. Downloaded build artifacts/Go executables, compilers, DB/runtime provisioning and services are labeled models; requires admitted upstream CSS/supervisor references and native PHP/Dotenv prerequisites |
| 26 | `maintenance-replacement-review.test.sh` | Native GNU/Alpine merge-type and destination-symlink refusal; planned-partial rollback versus unrelated root/nested writers; source hardlink/independent-directory metadata; checked partial-link/full-copy failure and actual loop-backed ext4 cross-device fallback; lossless array and invalid-path controls; populated-tree bytes and bounded operation counts. Requires root/private mount namespace and `ALPINE_BUSYBOX`; large50k proof uses `REPLACEMENT_LARGE_SIZE=50000`, freshly admitted `REPLACEMENT_TASK_WORKSPACE` and explicit `REPLACEMENT_TASK_BUDGET_BYTES` (account for any task data outside that workspace before supplying it), with every fixture under disk-backed TMPDIR and the existing8GiB root reserve retained |
| 27 | `maintenance-merge-inplace.test.sh` | Native populated old-only directory/file/hardlink identity and actual copy-byte accounting, independent SUCCESS writer in merge/dot-merge, conflicting restore aside retention/no nesting, and newly appearing native bind mounts inside stage/aside before cleanup |
| 28 | `maintenance-go-minimum.test.sh` | Actual source minimum/toolchain parsing, installed-satisfying/no-downgrade, checked minor-patch/legacy tag selection, explicit pin priority, duplicate/malformed/failed-producer/no-match/download negatives and installed executable consumer; tiny downloaded artifact executables are explicitly models |
| 29 | `maintenance-runtime-hooks.test.sh` | Cold Radicale/Discourse/ThingsBoard/AliasVault fresh/update/failure/retry hooks, native TOML/INI parsing, both STD modes and actual persistent files/units/pending owner. Private LazyLibrarian real offline uv/Python3.12/venv/install/import and generated ExecStart interpreter consumers cover initial and unchanged update selection. App source, compilers, OS/runtime/database provisioning and service controls are models, not full app/systemd acceptance |
| 30 | `maintenance-build-hooks.test.sh` | Cold Tracearr/Twenty/Kima/Paperclip/Paperless fresh/update/failure/retry paths. Native Node shared/emails/logo and migration-environment consumers; native Dotenv/JSON and actual v2/v3 Paperless filters; exact pnpm diagnosis, preservation, restart overrides and before-effects refusals. Neural artifacts/checksums, compilers, database and services are explicitly modeled |
| 31 | `maintenance-node24-vite.test.sh` | Native Node24 checks every declared engine range in the supplied AliasVault lockfile using npm's semver implementation, installs the resolved Vite with strict engines and observes generated HTML/JS from a bounded compiler fixture. Requires admitted `RUNTIME_NODE`, `RUNTIME_NPM` and immutable `RUNTIME_EXTRA_REFERENCES`; not the whole app build |
| 32 | `maintenance-paperless-format-source.test.sh` | Actual immutable v2 function and v3 ConsumerFilter/watchfiles demonstrate wildcard-directory and absolute-root counterexamples. Native Dotenv parses JSON and quoted secrets; these expected capability differences support checked refusal, not an approximate conversion |
| 33 | `maintenance-webtrees.test.sh` | Actual fresh/update/same-version cold hooks; native Caddy validation before publication/service control and private-network HTTP403 protected files versus200 exact immutable upstream CSS/JS. Custom Caddy bytes, validation failure, data and failed-copy boundaries are observed; PHP/DB/service/network commands are modeled |
| 34 | `maintenance-zigbee2mqtt.test.sh` | Actual cold update, native tar/zstd decompression and archived settings/database bytes in both STD modes; repeated same-version unique archives, producer/sink failure status and partial cleanup; source/build/copy failure data preservation. Network/build/service commands modeled |
| 35 | `maintenance-immich.test.sh` | Cold fresh/update/source-pin/library/CPU/same-version/missing-record/failure controls, native selected-source country-name reader and live CLI publication checks; disk-backed cross-device global scratch proves app-disk projection without full-copy fallback; each pnpm/tool/ML/publication failure checks exact current-stage cleanup, prior unknown-stage retention, source inputs and status/retry/pending truth. All mutable roots are validated/mapped before execution with VM-global pre/post boundaries. CLI artifacts, image/app compilers, ML, DB/service and other downloads are explicitly modeled |
| 36 | `maintenance-retry-callers.test.sh` | Native execution of actual Frigate wheel and all eight Immich Python/ML loop fragments in quiet/verbose modes; all three attempts, reachable third-attempt recovery, exact exhaustion status and no false continuation/success. Dependency commands are models |
| 37 | `maintenance-template-lock.test.sh` | Real concurrent processes, flock/FD/inode lifetime, atomic archive publication, different TMPDIRs, cache aliases, independent storages/names, ancient mtime, waiter/ERR/EXIT/death, surviving productive child and guest-PTY spinner. Actual tar/xz/openEuler bytes and unsafe file/owner/mode/read failures; pvesm activation/path, pveam catalogue/download and pct boundaries are explicitly modeled |
| 38 | `maintenance-update-lock.test.sh --native` | Actual owner/wrapper/EXIT/cleanup, cold LXC/addon writers, installed exec and lxc_setup; native util-linux/Alpine BusyBox, safe metadata, fresh-wrapper hook borrow, transient non-exported obligations and productive-child death. Real identified spinner is observed alive while owner is held and after launcher SIGKILL, with PTY master/drainer alive; a core copy with only the detach call removed must fail (`--ui-no-detach <core>`). `--review-baseline <preserved-subjects>` tests pre-correction owner/batch behavior; `--baseline <original-framework-dir>` tests the old pending race. Whole batch partial75, successful-CT reboot and ordinary failure execute with recording PVE/network boundaries, never real CT/backup operations. Requires root, private disk TMPDIR and `ALPINE_BUSYBOX` |

The build-hook Paperclip controls include actual fresh install with inherited
INSTALL_LOG and higher-priority _HOST_LOGFILE in both STD modes. Only an exact
structured stale-lock failure unlocks; other failures remain fatal. The OneDev
compatibility controls retain unknown legacy extraction paths and exercise failed
version selection followed by a clean archive retry with no old-only jar mixing.
Webtrees native controls cover optional root matcher, trailing slash and quoted
equivalent static forms, plus checked unrelated/ambiguous-root refusal. Immich's
private app stage and its call-scoped publication projection must share the live
install disk. A loop-backed global scratch filesystem stays separate. Exactly the
current owned app stage is cleaned on checked build/publication failure; original
failure status wins if cleanup also reports failure, and cleanup failure cannot
become overall success. The existing venv's in-place ML dependency synchronization
is not an atomic rollback contract.

Forgejo's native acceptance requires explicitly owned fresh CTs and actual HTTP
onboarding/port80, SSH clone+push/independent-consumer and real custom-home/key/
data/port update outcomes for Debian and Alpine independently. These are separate
native fixtures with explicit admission/ownership; source-only tests cannot mark
a resource-blocked variant verified. Every nested workload, daemon and Git/SSH
client uses a disk-backed project TMPDIR writable by its actual operating user.

Example commands **inside the admitted VM**, with TMPDIR already set:

```bash
python3 -B tests/run --run --context "$CONTEXT" --suite maintenance-silent --mode fixture
python3 -B tests/run --run --context "$CONTEXT" --suite maintenance-cleanup --mode native-fixture
python3 -B tests/run --run --context "$CONTEXT" --suite maintenance-temp-root --mode native-fixture
python3 -B tests/run --run --context "$CONTEXT" --suite maintenance-build-temp --mode fixture
python3 -B tests/run --run --context "$CONTEXT" --suite maintenance-bundle-bootstrap --mode fixture
python3 -B tests/run --run --context "$CONTEXT" --suite maintenance-update-lock --mode native-fixture
```

`update-pending.test.sh` binds the pending directory and maps the maintenance-lock
literal into the same owned disk fixture, leaving the real framework namespace
and workspace untouched. The affected app/cleanup/bootstrap/consumer fixtures
likewise map only the new lock literal while retaining their original assertions;
the owner still executes native flock/stat/mkdir. These modes require root and a
root-owned private TMPDIR ancestry without group/world-writable components.
`container-install-failure.test.sh` preserves both inherited-creator/default and
explicit receiving `var_lxc_tmpdir` assertions; its unset-creator allocation case
labels and instruments the legacy default rather than writing into guest RAM.
These fixtures establish helper/lifecycle outcomes, not full application installs,
real package maintenance or postponed hardware behavior. Every native command
status must be captured before reporting a result; an infrastructure/fixture
failure is not proof of the target regression.

The cleanup test includes no-new-release success explicitly: no deployment occurs,
but successful EXIT cleanup still runs once, including the package manager's
autoremove behavior. This is the approved success contract, not a failed update.
Unrelated `tmp*`/`tempfile*` files in custom and system-like temporary roots and
shared temporary contents must survive cleanup; package/language cache assertions
remain unchanged. New receiving intermediate components use0755 and only the
selected leaf uses01777; tests observe nonroot temp creation, inability to squat a
removed leaf and owner recreation. Existing selected paths retain
metadata and must already support the intended child users. This receiving
contract does not change private agent workspaces or SSH TMPDIR permissions.

### Template-cache lock fixture

The template-lock test requires root and creates private mount/network/PID
namespaces. It hides actual framework metadata, storage configuration, local
template cache and subuid/subgid files behind owned disk fixtures. Source and
TMPDIR paths are preserved from their actual first components below managed
metadata, with no project/workspace/domain assumption. The inherited guest `/tmp`
is remounted read-only as a write tripwire, never rebound to disk. Actual catalogue
and log destinations are read-only, and their hashes/metadata are compared before
and after each run. Evidence and concurrency timelines remain at the printed
disk path.

Every PVE command boundary is a recording executable, including timeout's child;
native paths are also shadowed inside the namespace. Positive update/final-list/
producer/pct probes and expected probe transcripts must exist: a crashed observer
or empty output cannot pass. Real flock is only wrapped to record entry, then
executes unchanged. Waiter entry is observed while the controlled publisher still
holds its real inode. Full non-Alpine PTY cache-work and mid-publisher launcher
death check all process FDs after productive work ends; the separate helper death
checks are not substituted for that endpoint.
Launcher status is recorded independently: the PTY master/drainer remains alive
through actual publisher completion and the FD/flock assertions, and closes only
after explicit assertion release. A bounded intentional nonproductive TTY writer
inherits the real lock FD; the suite must detect it while its heartbeat still
advances, stop only its verified PID/starttime/command identity, then observe an
available inode before closing the terminal. Terminal-induced cleanup cannot
substitute for productive descriptor lifetime.

It does not create a real CT, run native catalogue/network/package maintenance or
prove real PVE download-worker behavior. The model publishes real complete
archives atomically; real tar/xz and consumer files, inode identity and FD lifetime
are observed. Repair producer/validation failure, exact local/fallback terminal
statuses, safety refusal, final223, storage.cfg resolution and fallback stack retry
are covered. The newer-template prompt is unreachable with the current discovery
contract (local selection clears ONLINE_TEMPLATE), so changed-name preservation is
honestly tested at the actual prepare-owner boundary, not called a full prompt run.

```bash
# Inside the admitted VM, with disk-backed TMPDIR already set:
timeout --signal=TERM --kill-after=60 600 bash tests/maintenance-template-lock.test.sh --native
timeout --signal=TERM --kill-after=60 600 bash tests/maintenance-template-lock.test.sh --baseline "$OWNED_BASELINE/build.func"
```

For that negative control, preserve/hash the old `build.func` and matching
`error_handler.func` below the disk workspace. In a separate old-subject copy
replace **only** `lockfile="/tmp/template.${TEMPLATE}.lock"` with
`lockfile="${LEGACY_LOCK_ROOT}/template.${TEMPLATE}.lock"`. Pass the copy as the
baseline argument, with the original error handler beside it. The harness requires
that instrumentation and supplies its owned disk LEGACY_LOCK_ROOT. This is not
untouched native old code; the original forbidden write must never run to get RED.
Lock-only controls extract the actual old acquisition block; full-create controls
execute the whole old function. `--review-baseline <owned-build.func>` additionally
exercises newly added review checks on a preserved safe framework subject, skipping
only the unchanged300-second timeout gate; native default always includes it.
`--pty-baseline <owned-safe-test.sh>` extracts only a preserved old PTY transport
into the current safe harness, adding status/FD observations without changing its
close-on-launcher-exit lifetime. This is a labeled transport negative control,
not a product mutation or replay of an older command boundary.
Intended RED means observed ownership/lifetime/behavior failures with an unchanged
real-node boundary, never fixture setup failure.

`uv-project-version.test.sh` is a live runtime test: it additionally checks a closed
uv range and runs the real uv/project Python consumer. `github-force-deploy.test.sh`
uses live release metadata/assets. Run these only in the assigned VM's disk-backed
namespace with writable runtime/profile/cache/completion paths isolated. Network
or rate-limit failure is a recorded live-proof blocker, not a passing mocked test.

Template/update-lock and Arr private metadata projections share `lib/fixture_mounts.py`.
Before isolation it records source/TMPDIR and original mounted-subtree object
identities/backing facts, recursively clones required managed subtrees, then
checks the canonical consumers after projection. A nested task bind must survive;
a foreign overmount or unreachable source/temp still refuses. The entrypoint
regression exercises real nested source and TMPDIR mounts, an old nonrecursive
negative control and changed-mount refusal. Inputs with asserted public modes
are created explicitly; private supervisor umask and evidence modes stay intact.
The same explicit input-mode contract applies to native package trees and the
Kosmozoo fixture's synthetic OS, before its deliberate denied-access controls.

End-to-end test scripts for community scripts against the PVE VM. Each
script installs a community LXC script on the PVE testbed, validates the
result, and reports pass/fail.

## Globnotes native-Deno maintenance

`maintenance-globnotes.test.sh --native` runs the actual cold-generated hooks,
release helpers, native filesystem operations and systemd EnvironmentFile parser
in private root/mount fixtures. Release responses, compiler output and app/service
HTTP boundaries are models in that focused suite. Its baseline mode is an
expected-failure control against the obsolete installer, not a migration test.

The `--native` lane requires a working C17 toolchain in the test guest (`cc`,
C library headers and a linker; e.g. `build-essential` on Debian). It builds
the v3 service process shim once before running hook cases. `--baseline`,
`--runtime-lock-only` and `--python-syntax-only` do not need a C toolchain.

The focused suite first compiles every literal Python heredoc in itself and the
native harness without executing those programs. `maintenance-globnotes.test.sh
--python-syntax-only` runs just this guard; optional file arguments support negative
controls. Unsupported Python-heredoc headers fail closed. This covers unexecuted
native stages that Bash syntax/format/lint checks cannot parse.

The separate `maintenance-globnotes-lxc.test.sh` and
`maintenance-globnotes-browser.mjs` use the installed application. Their original
native evidence came from `proxmox-scripts-underground-globnotes-deno` on Ark;
those identities and protected baselines are historical controls, not permission
to retarget or adopt current resources. Current invocations require shared
source/operation admission in the assigned guest, plus the strong manifest's
root-owned workspace, source and disk-backed TMPDIR. The native runner
requires `--guard-manifest <absolute-file>` and validates VM/filesystem identity,
source/index bytes and modes, declared input hashes, protected data, storage floors
and CT/MAC/volume ownership **before creating evidence, locks or lifecycle effects**.
It does not use the legacy destructive harness below. Corrected creation proofs
use CT2112 (`default`) and CT2113 (`custom`), with independent browser profiles and
private credentials; pre-correction CT2110/2111 remain stopped retained evidence.
The native runner rejects those earlier IDs for lifecycle work.

### External native guard (schema version 1)

The guard is task-owned JSON data, root-owned and not group/world writable in the
guest. It contains no executable expressions. Prepare it from independently
verified provisioning/preservation receipts and compare current facts to those
receipts; never refresh unknown protected values just to make a check pass.
All paths are canonical absolute guest paths. Missing/invalid/mismatched guards,
missing tools or source/index differences fail closed. `--stage guard` performs
the same admission/protection checks without starting a CT or browser.

| # | Required field | Shape / meaning |
|---|---|---|
| 1 | `version` | Integer `1`; unknown top-level fields are rejected |
| 2 | `workspace` | Root-owned disk-backed task workspace; checkout is its `source`, TMPDIR its `tmp`, evidence below its `artifacts` |
| 3 | `source` | `{ "tree": "<expected Git index tree SHA1>", "uid": <checkout owner UID> }`; all indexed working files, modes and Git blob availability are checked using Git/Python, with no delivery-only helper files |
| 4 | `vm` | `{ "uuid": "<DMI UUID>", "root_uuid": "<root FS UUID>", "serial": "<vda serial>", "disk_bytes": <integer> }` |
| 5 | `protected.checkout` | File reference `{ "path": "<inventory JSON>", "sha256": "<SHA256>" }`; inventory maps root-relative names to numeric `mode`, `uid`, `gid`, optional regular `sha256` or symlink `link` |
| 6 | `protected.pve_tree` | Same file-reference shape; original pmxcfs `tree` rows `[inode,parent,version,writer,mtime,type,name,data]`, blob data hex-encoded; the historical `pve` subtree is checked against the read-only database |
| 7 | `protected.lvs` | Map LV name → `{ "uuid": "<LV UUID>", "bytes": <integer>, "inactive": <boolean> }`; `inactive:true` also requires the historical thin CT LV to remain inactive |
| 8 | `protected.retained_cts` | Map protected stopped CT ID → `{ "config_sha256": "<native config-file SHA256>", "root_path": "<retained raw root>", "fs_uuid": "<recorded FS UUID>" }`; native moves/grows are recorded here, never encoded in the harness |
| 9 | `fixtures` | Map authorized mutable CT ID → fixture record below; these are separate from the stopped protected CTs |

Each fixture record has exactly `role` (`default`/`custom`), `ip`, `mac`, `name`,
`state` (absolute app state path), `lv_uuid`, `fs_uuid`, `baseline` (explicit
artifact directory), `receipts` and `completed` (boolean). For an authorized fresh
installation only, volume identities start as JSON null and baseline may equal
the new evidence directory: absence is checked, then the guarded creation intent
and resulting identities are retained before further effects. Existing volumes
are never adopted through that path.

`receipts` maps labels to the same `{path,sha256}` file-reference shape. A completed
fixture requires `identity.json`, `install.status`, `installer.sha256`,
`browser/fixture.json`, `target` and `completion`; custom fixtures also require
`operator-env-expected`, `http-fixture.json`, `http-provider-unit.txt` and
`update.status`. Except `target`/`completion`, these paths must equal
`baseline/<label>`. `completion` references the original completed native record.
`target` references a retained genuine selection record containing `tag`, `version`,
peeled `commit`, published GitHub `release` JSON and `gitObjects` used to peel the
tag. Keep original creation and transition records, even if a later release exists.
Only the small declared continuation inputs are copied to a new evidence directory;
the original artifact directory is never overwritten.

Completed `all` runs are read-only preservation continuations: they do not replay
setup, notes, settings, no-op, consent, import-consume or update operations. They
compare the deployed version/commit to the **original** target and capture current
published latest as a separate observation. New installs/updates record genuine
selected published metadata and resolve annotated tags to a commit; mismatches
report a possible external-input race and stop without replay or result relabeling.
Only the initial custom fixture input remains fixed at v2.3.3.

The strong manifest additionally declares `topology`: bridge, storage,
template_storage, vg, pool, root_prefix, source_url and dependency_url. These
replace actual network/storage assumptions only; protected data, historical
baseline identities and existing capacity floors retain their original checks.
URLs are bound to the admitted private guest network and candidate publisher.
An available authenticated Debian13 template and ordinary framework storage
checks remain prerequisites. The browser driver additionally needs pinned Deno2.9.6
at the workspace's `tools/deno`, a nonroot sandboxed Chromium with private disk
profile/cache/temp storage and loopback-only CDP9335, and ordinary OS resolution
of `globnotes.home` to the active CT. The application origin is always
`http://globnotes.home` on port80, with `isSecureContext === false`.

`--runtime-lock-only` is the focused narrow regression interface. It verifies both
real cold hooks' released-lock invariance, exact runtime seed, private0750/0600
ownership, nonroot write boundaries and absolute service argument. The full
focused suite also checks restoration of the previous runtime lock with old code
after failed publication/health. The native service must use
`--lock=/opt/globnotes/runtime/dependency-lock/deno.lock` while retaining cached-only;
the released source lock remains immutable. New-generation lock metadata is seeded
afresh rather than merged with a previous generation's plugin integrity entries.

The native runner exposes explicit stages so a failed observer does not cause
onboarding, saved notes or settings commits to be replayed:

| # | `--stage` | Actual boundary |
|---|---|---|
| 1 | `install` | Full host bootstrap; default current stable release on2112 or initial v2.3.3 plus a space-containing public state override on2113; records status, source, CT/MAC/LV identity and resource samples |
| 2 | `checkpoint` | Existing successful install only; HTTP version/revision, baked override context, permissions and native unit/disk evidence |
| 3 | `first-run` | Real wizard/password login, nested Source and WYSIWYG create/edit/save, exact API/UI/disk values, search/open and plugin settings/Worker consumers |
| 4 | `finish-settings`, `verify` | Guarded continuation or read-only consumer observation of the original fixture; never recreates its notes or repeats setup |
| 5 | `restart` | Real service restart, unchanged auth/operator configuration and fresh browser login/content/search/settings consumers |
| 6 | `noop` | Plain installed update command in the default role; requires exit0, unchanged MainPID and identical code/environment/installed-marker hashes |
| 7 | Dependency outcome | Actual cached-only Worker command/private-state outcomes are required; a cache directory or successful cache command alone is insufficient. Earlier npm diagnostics remain external retained evidence |
| 8 | `inspect`, `stop` | Identity-checked observation or graceful stop of only the recorded CT; retains its data and evidence |
| 9 | `http-prepare`, `http-consent`, `http-before` | Separate HTTP-module fixture, service-account cache preparation, normal UI import consent and an actual Worker/data outcome only after the private provider is stopped |
| 10 | `update` | Plain v2.3.3→selected published latest installed update command, gated on a successful offline dependency baseline; records selected tag/peeled commit, unchanged persistent hashes, provider unavailability, retired-stage cleanup and sampled RSS/cgroup/swap/CPU/disk/cache measurements |
| 11 | `all` (default) | Resume the recorded installed fixture and its completed setup/note/settings flow; fresh core consumers, default no-op or custom release transition/offline dependency continuation, final consumer screenshot and graceful fixture stop |
| 12 | `force-measure` | Separately authorized one-time current-version `update --clean` on the completed custom fixture, provider still stopped; captures full native build resources and preservation, then a real offline import/private counter3 and fresh read-back. Never substitutes for the original released-version transition |
| 13 | `guard` | Explicit manifest, source/index, tool, protected-data/identity and storage-floor checks; no CT/browser start |

For example, inside that guest after prerequisite/admission checks:

```bash
export TMPDIR=/var/lib/scripts-underground/globnotes-deno-refresh/tmp
timeout --signal=TERM --kill-after=60 900 bash tests/maintenance-globnotes.test.sh --native
timeout --signal=TERM --kill-after=60 3600 bash tests/maintenance-globnotes-lxc.test.sh --native --guard-manifest /var/lib/scripts-underground/globnotes-deno-refresh/artifacts/native-guard.json --ctid 2112 --role default --origin http://globnotes.home --cdp http://127.0.0.1:9335 --evidence /var/lib/scripts-underground/globnotes-deno-refresh/artifacts/corrected-default --stage install
# Complete native acceptance resumes a successful, recorded installed fixture:
timeout --signal=TERM --kill-after=60 3600 bash tests/maintenance-globnotes-lxc.test.sh --native --guard-manifest /var/lib/scripts-underground/globnotes-deno-refresh/artifacts/native-guard.json --ctid 2112 --origin http://globnotes.home --cdp http://127.0.0.1:9335 --evidence /var/lib/scripts-underground/globnotes-deno-refresh/artifacts/final-default
timeout --signal=TERM --kill-after=60 3600 bash tests/maintenance-globnotes-lxc.test.sh --native --guard-manifest /var/lib/scripts-underground/globnotes-deno-refresh/artifacts/native-guard.json --ctid 2113 --origin http://globnotes.home --cdp http://127.0.0.1:9335 --evidence /var/lib/scripts-underground/globnotes-deno-refresh/artifacts/final-custom-state
```

Supervise potentially long native stages with owned finite guest systemd units
and retain their logs/statuses before resuming. A successful earlier stage is not
whole-native acceptance: that also requires the real published-release transition,
preserved authentication/settings/secrets/notes/search and a previously working
cached dependency to function after publication without dependency refetch. The
v2.3.3→v2.4.0 pair shares Deno2.9.6; runtime-pin transition and removed-endpoint
controls have their separate focused proof boundary. Unsupported phases fail
closed rather than reporting native completion.

Failed dependency commands retain their attempt flags and native diagnostics.
The complete runner will not automatically retry a command whose outcome needs
inspection, reapprove permissions after an update, or turn a standalone Deno
probe into an application preservation baseline. Raw resource samples distinguish
the owning CT parent cgroup, process RSS and filesystem/thin-pool free space.
They also capture `memory.max`, `memory.swap.max`, `memory.swap.current` and
`memory.swap.peak` where supported (null means unavailable). Update summaries give
sampled swap current maximum and kernel cgroup-lifetime peak separately; without
a kernel peak, samples establish only a lower bound, not zero lifetime swap.
Record pressure/event deltas and successful native build outcomes. A memory peak
below a configured hard cap is not independent evidence of adequate headroom.
Historical operations that did not record swap have **unknown** swap peaks even
if their final process VmSwap snapshot was zero. A later instrumented forced build
is additional evidence and does not rewrite that historical limitation.
The runner restores its exact pre-run hosts bytes, stops its own browser and
gracefully stops its recorded CT on exit; original fixtures/data stay retained.

## Application and live consumers

Select these through `tests/run --run --context "$CONTEXT" --suite <suite>
--mode <mode>` inside the admitted guest. Prerequisites and resource peaks are
admitted before creation/download; missing network/packages/resources block the
positive proof. Use exactly the context's CTID; never choose another free ID.

| # | Suite / mode | Required downstream observation |
|---|---|---|
| 1 | `calibre-web-automated / nested-install` | Normal unchanged framework/bootstrap install; all four CWA services, `abc`, four application/data paths, HTTP80 and clean logs. Hash the selected admitted EPUB; actual CSRF login/upload plus bounded fresh-session polling must show after>before AND the selected title's populated library DB/file consumer. Upload200 alone fails. |
| 2 | `odysseus / nested-install` | Normal framework install, `odysseus` service, `/opt/odysseus` and actual HTTP80 response. |
| 3 | `codeberg-release / fixture` | Original deterministic selection/pin/timeout/failure/preservation/concurrency assertions and zero leaked stages. |
| 4 | `codeberg-release / live` | Actual three Codeberg consumers (Autocaliweb, Forgejo, Readeck), selected markers/configuration/executable versions. Endurain uses GitHub. |
| 5 | `codeberg-release / bundle` | Candidate-only publisher, owned CT, self-contained normal `build_bundle` consumer and actual Readeck version/marker. No supplied numeric CT or arbitrary URL. |
| 6 | `romm-player-serving / setup, live-runtime` | Separately admitted setup in the owned generic runtime CT; actual `.7z`/ZIP/TAR deployment, Angie routes/isolation headers and loader/core bytes. Mutable `/opt/romm` disappears only with exact-owned retirement. This is not full RomM/gameplay proof. |
| 7 | `uv-project-version / live-runtime` | Real selected uv/Python/project consumers, closed range, precedence/cache and trap preservation; runtime/profile/cache/completion are isolated in the CT. |
| 8 | `github-force-deploy / live-runtime` | Actual same-version idempotence and forced repair of damaged executable bytes without falsifying its marker. |
| 9 | `romm-live-verification / installed-probe` | Explicit existing trusted CT lineage/delegation; unchanged service/HTTP/assets/Redis scheduled/ordinary+scan queue consumers. Guard/dispatch-only evidence is labeled separately from installed acceptance. |

`tests/assets/the-raven-noimages.epub` is the public-domain Poe/Gutenberg fixture.
The context's selected input path/hash is authoritative, including when using a
different TEST_BOOK. Private cookies and credentials never belong in source or
published evidence. Preserve original failure statuses and truthful resource
states, and checksum-copy guest-only evidence before retiring successful owned
resources. Failed/unknown resources are retained for inspection.

The registry and both workflow regressions are test infrastructure, not a new
application installer. New suites register fixed source consumers and their
appropriate effect class, reuse shared admission and keep their own actual
consumer assertions. Never turn a recording pct model into a native CT operation.

Contribution verification is still a later gate: successful commands, nonempty
catalogue output and a home-page title do not prove it. Before claiming that gate,
observe actual JSON catalogue/AST contents and the generated HTML pages' script,
AST and catalogue crosslinks on the exact output projection. These outcomes have
not been verified by the source/admission checkpoint.
