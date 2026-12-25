# Architecture — LXC scripts

> Audience: maintainers of `misc/build.func`, the bootstrap shims, and the
> LXC framework.
>
> Scope: LXC scripts in detail, addon and VM scripts in brief. The PVE type is
> stubbed here and will be detailed in a future pass.

## 1. Overview

Each script in this repo is a single file. The user's CT script declares
configuration variables (APP, resource defaults) and bash functions that
serve as lifecycle hooks (install_script, update_script, etc.). The script
ends with `source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "appname" -- "$@"`,
where `appname` is the literal filename stem. This loads the framework and runs
the install path while preserving caller arguments.

The bootstrap shim is the orchestrator. It loads the framework files,
guards preconditions, and invokes framework functions — it does not call
user hooks directly. Framework functions own their respective lifecycle
stages and invoke the appropriate user hooks as part of their work.

## 2. The four script types

- **LXC** — creates a full LXC container on the Proxmox host, runs
  install logic inside it, finalizes with metadata and success messages.
  This document covers LXC in detail.

- **Addon** — runs inside an existing LXC (the user has an already-running
  container and wants to install something into it). Own bootstrap
  (`misc/bootstrap/addon_lxc`) and framework module (`misc/addon_lxc.func`).
  Install is guarded by a marker; update/uninstall run as self-contained
  bundles baked at install time.

- **PVE** — runs on the Proxmox host directly (no container creation).
  Procedural scripts that use the framework as a utility library.
  No hook contract.

- **VM** - creates a Proxmox VM from a disk image or an installer ISO.
  Own bootstrap (`misc/bootstrap/vm`) and framework module (`misc/vm.func`).
  Nothing is installed from outside: the product comes with its image or
  installer.

## 3. Bootstrap shims

### 3.1 LXC — `misc/bootstrap/lxc`

The shim loads the framework and invokes its checked entry:

```bash
source <(curl -fsSL "${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}/misc/build.func") 2>/dev/null

declare -F _lxc_bootstrap >/dev/null || { printf 'FATAL: LXC bootstrap entry not loaded\n' >&2; exit 111; }
_lxc_bootstrap "$@"
```

Every line is `source`, a guard, or a framework function call. The shim invokes
no user hook directly. `_lxc_bootstrap` captures the optional producer tuple
`--script-id <id> --` into a local before defaults, then runs `variables`,
`color`, `render_header`, `catch_errors`, `lxc_setup`, `build_container` and
`complete_install` in order. Only remaining arguments reach `lxc_setup`.

- Line 1 sources `build.func`, which as a side effect pulls in
  `core.func` and `error_handler.func` and runs setup
  code (`load_functions`, `catch_errors`).

- The guard refuses an unavailable framework entry with 111.

- The entry sets up the framework's global state: normalized app
  identifiers, ANSI color vars, strict-mode error traps.

- `lxc_setup` dispatches by context. On the Proxmox host it runs
  the whiptail menu (via `setup_script`) to collect container settings.
  Inside an existing container it runs the update flow instead.
  If `start` returns, the install path continues.

- `build_container` creates the LXC, runs the app installer
  inside it, checks the result, fires `post_build_script`.

- `complete_install` queries the container for network info,
  sets the PVE web-UI description, fires `post_install_script`, prints
  the final success message.

#### Hooks owned by framework functions

| Hook | Owner | Runs |
|------|-------|------|
| `header_info` | `render_header` | Host, early in bootstrap |
| `pre_build_script` | `build_container` | Host, before LXC creation |
| `install_script` | `build_container` | Container, via install bundle (self-destructs) |
| `post_build_script` | `build_container` | Host, after install completes |
| `post_install_script` | `complete_install` | Host, as final step |
| `update_script` | — | Container, via `/usr/local/sbin/update` (persistent bundle; aliased to `/usr/bin/update` so bare `update` works in minimal-PATH shells like `pct enter`) |
| `uninstall_script` | — | Container, via `/usr/local/sbin/uninstall` (self-destructs on success) |

#### Hooks NOT invoked by the shim

`update_script` and `uninstall_script` are not part of the install path.
They are invoked from inside the container later via self-contained
bundles pushed at install time:
- **Update**: `/usr/local/sbin/update` (persists after install)
- **Uninstall**: `/usr/local/sbin/uninstall` (self-destructs on success)
- **Addon variants**: `/usr/local/sbin/update_<slug>`,
  `/usr/local/sbin/uninstall_<slug>` (same lifecycle rules)

Update bundles and `lxc_setup` run `update_script` through `run_update_script`
(core.func): `update` or `update --clean`, other options exit 65. The runner
acquires a fresh per-app maintenance owner before pending admission.
LXC preparation now runs the resource adapter after fresh ownership but before
pending/FORCE/hook/cleanup admission, including hooks that omit their own check.
Refusal or query failure preserves prior pending bytes and arms no cleanup. The
public LXC invocation owns a fresh non-exported four-value consent tuple; repeated
hook checks reuse only identical required CPU/RAM and freshly measured actual
CPU/RAM. Changed inputs or failed probes cannot reuse it. Independent invocations
and direct adapter calls outside that owner perform normal admission. Addon
literal baseline preparation remains separate; shared confirmation is stateless.
One stable
empty root-owned 0600 one-link inode lives under the private 0700
`/var/lib/scripts-underground/maintenance-locks`; its nonsymlink ancestors must be
root-owned and not group/world writable. Existing unsafe metadata is refused,
never repaired. Opening checks path/FD identity, using executable flock/stat/mkdir
rather than caller function models. No filesystem-type or findmnt dependency is
introduced. Canonical keys use the existing NSAPP/APP_SLUG: 1–64 ASCII lowercase
alphanumeric/dot/underscore/hyphen bytes, starting alphanumeric. Different keys
and CT filesystems remain independent.

`app_maintenance_acquire(key)` can acquire a direct owner or borrow the matching
validated FD in that owner's productive fork lineage. Owner state stays
non-exported, including under set-a; exported/imported values are discarded. An exec'd command
acquires independently. A different-key borrow or re-entering the terminal update
runner in the same lineage refuses 70. Bad keys return 65, unsafe/unavailable
infrastructure 69 and contention 75. Nonblocking `flock -n FD` supports util-linux
and compatible BusyBox applets; BusyBox's coarser native status 1 fails closed 75.
Missing executables fail before update effects, without package installation.
Diagnostics use builtin stderr output, avoiding another owner's shared spinner
PID file. Lock inodes are never unlinked, replaced or age-deleted.

The main update shell keeps its FD through hook subshells, app recovery and outer
EXIT cleanup/pending retirement. No second global EXIT trap or explicit unlock is
needed: the last kernel FD closure releases ownership. Productive children retain
it after launcher death until their work ends. Only msg_info's actual background
UI spawn closes the maintenance FD before spinner; foreground spinner calls and
productive work do not. Fresh acquisition also installs a framework-owned
service-launch boundary first in PATH for installed executable `rc-service`,
`openrc`, `supervise-daemon`, `start-stop-daemon`, `service`, `systemctl` and
`systemd-run`. Private per-key `.KEY.services` directories under the validated
lock namespace hold atomically published wrappers. A wrapper restores the prior
PATH, validates the baked descriptor's device/inode, closes only that descriptor,
then execs the resolved real tool with unchanged argv, stdin and status. Services
therefore do not keep update ownership even when their manager spawns locally,
as OpenRC's supervise-daemon does. Ordinary productive descendants still inherit
the lock, including after launcher death. Same-key borrows reuse this boundary;
independent nested owners chain inherited boundaries. Existing unsafe wrapper
metadata or missing publication executables refuse69 before hook effects. Manager
availability probes retain their meaning because absent tools get no shim.
The per-key directory is reusable metadata, not an EXIT-cleaned stage: a
productive descendant may need it after its launcher dies. Publication removes
only its exact private incomplete file on failure. This is a name-resolution
boundary, not interception of absolute executable paths, direct init scripts,
shell functions or deliberately replaced PATH values; those consumers must be
audited. Directly daemonizing productive commands outside a service manager still
retain the descriptor and are not silently reclassified as detached services.
This protocol covers participating generations only: drain old unguarded updaters
before deploying/refreshing frozen bundles. Framework source-time bootstrap still
precedes update ownership; this does not promise no effects from an old/missing
transport prerequisite before the runner is reached.

`app_maintenance_contents` emits the component-owned acquisition function closure
with checked `declare -f`. It emits definitions only, without current owner state,
descriptors, initialization or traps. Offline consumers do not select or name its
private dependencies. The cron updater's manager uses this public emitter when
publishing its self-contained worker. Both scheduled and manual execution acquire
the literal `cron-update-lxcs` key before config parsing or PVE effects, keeping the
FD through metadata, upgrades and graceful restoration. A busy worker returns 75;
unsafe or unavailable locking returns 69 before target effects. Refresh existing
workers and drain unguarded generations before relying on this serialization.

Addon update bundles pass their literal `addon_baseline` preparation to internal
`_run_update_script`, so baseline runs under the same owner but before pending and
FORCE admission. Its failure preserves the original status and prior flag without
arming app cleanup; invalid user options refuse before preparation. Core does not
know its addon consumer or expose arbitrary preparation as a user option.

A flag in
`/var/lib/scripts-underground/update-pending/<app>` is written before the hook and
removed only when the run exits 0. If the flag already exists, or `--clean` is
given, the run sets `UPDATE_FORCE=1 FORCE_DEPLOY=1`: release checks report
"due" and the current version is redeployed through the app's normal path.

`run_update_script` marks successful-update cleanup as due before entering the
hook. The framework's `on_exit` owns that cleanup for both a normal hook return
and an explicit successful `exit`. It captures the original exit status, removes
its own EXIT trap, clears the cleanup-due flag before calling cleanup, and runs
noncritical cleanup in a subshell so a cleanup failure or explicit exit cannot
replace the update status or recurse. Failed hooks skip cleanup and retain their
pending flag; successful hooks clear it even when noncritical cleanup fails.
Success includes a no-op update that finds no newer release and exits 0. It still
runs the approved package/cache cleanup (including the package manager's
autoremove where applicable); absence of deployment does not reclassify success.
The single `cleanup_lxc` implementation is in `core.func`, using `pkg_clean`
when supplied by `install.func`, then the existing language-cache cleanup.
It never sweeps `tmp*`/`tempfile*` names from TMPDIR or shared temporary contents:
a directory selection does not establish file ownership. Bundle/API owners remove
their own exact stages at their lifecycle boundaries instead.
An existing hook that calls this public helper explicitly acknowledges the same
due cleanup, so its later successful exit does not repeat package/cache work.

Software upgrades do not resize container resources. Core owns the returning
`confirm_container_resources(requiredCPU, requiredMiB, actualCPU, actualMiB, label)`
admission boundary. Literal decimal values are checked before comparisons.
Unknown requirements and insufficient CPU or RAM require explicit y/yes consent;
No, empty input and EOF refuse. An unknown actual allocation is a checked error.
The no-argument `check_container_resources` adapter measures nproc/free inside the
container, uses explicit baked LXC_REQUIRED_CPU/RAM fields when present, otherwise
the direct caller's existing var_cpu/var_ram values, and explicitly exits
on refusal or query failure, including under conditional callers. No unattended
or initial-confirm flag authorizes this consent. Frozen update bundles retain
their existing generation and caller defaults; this adds no framework refresh.

The LXC entry captures app-supplied var_cpu/var_ram locally before defaults and
menus. The pair is the script's resolved input at that point, not the eventual
allocation. It passes the pair explicitly into build's internal `_lxc_setup`.
The compatible `lxc_setup` wrapper supplies its caller's current declarations.
Both source-update modes converge after profile loading and bind local
LXC_REQUIRED_CPU/RAM fields from that pair before the public runner, so imported
fields and profile mutations cannot replace source-owned requirements. Initial
and repair preparation pass the same captured pair explicitly with the source ID.
New update bundles always declare both LXC_REQUIRED_CPU and LXC_REQUIRED_RAM,
empty when unknown, so ambient fields cannot supply missing provenance. Explicit
zero remains zero; absent or invalid requirements require consent, never a zero
fallback. The internal optional `--requirements <cpu> <ram> --` bundle prefix
follows the optional identity prefix; it is not an installer CLI option.

The PVE batch updater reads literal script requirements as data only. Modern
bundles keep their maintenance namespace separate from source identity: exactly
one canonical `declare -- LXC_SCRIPT_ID=<slug>` selects that source script.
Missing, duplicate or malformed identity means unknown requirements and explicit
consent, with no guessed NSAPP filename request. Strict whole-file legacy thin
wrappers retain their literal selected `/ct/<slug>.sh` target. Neither pulled
updaters nor fetched requirement scripts are evaluated. The batch measures the
selected CT using `pct exec <CT> -- nproc` and
`pct exec <CT> -- free -m`, then calls the same core owner before software effects.
Missing or malformed metadata is unknown, never a sizing instruction or a
satisfied check. On pre-update refusal/error it gracefully shuts down only a CT
successfully started by that batch, checks the resulting status and reports
restoration failures. Pre-existing running state and backups remain intact.
When targets remain, a separate explicit y/yes answer continues the batch; empty
input or EOF stops it. Partial summaries distinguish declined, failed admission,
failed updates, unattempted and temporary/busy targets.

Raw updater status 75 remains conservatively temporary/busy, not authenticated
lock refusal: a hook can also return 75. It skips automatic shutdown, backup
rollback and reboot eligibility, retaining any backup and a batch-owned start.
It never enters pre-update refusal cleanup. Final status prioritizes observed
updater 75, then the first admission refusal/error, then the ordinary result.
Successful-CT reboot handling and ordinary non-75 backup recovery remain separate;
a restored failed update is not reported as an all-updated success.
The backup producer brackets its checked vzdump with selected-storage JSON content
inventory through pvesh. Exactly one new typed CT backup, associated with the
selected storage/CT and a unique token in the script-owned notes line, produces
the per-CT receipt. A missing note is failure even if vzdump only warned and
returned0. Duplicate, reused, ambiguous or foreign artifacts fail before software
effects; old backups removed by configured retention are not new artifacts.
Recovery revalidates that exact receipt before any stop and passes its literal
storage volid, including PBS IDs, to pct restore. Destination rootfs storage stays
separate. No latest/local glob, hook override or retention override is used.
The JSON parser accepts only explicit inventory/select-new/verify-exact modes
with checked arity; expected volume IDs are data and never select parser behavior.
Backup recovery has one checked script-owned state/stop/config-storage/restore/start
sequence. Stop is skipped only for a positively observed stopped CT; an actual
stop must be followed by stopped-state readback. Each producer retains its native
failure status; start is reached only after restore succeeds. Failed recovery
stops the batch immediately and identifies the failed step/status without guessing
resulting state. Owned-start cleanup runs synchronously after the selected outcome,
never as a background shutdown competing with restore. It also verifies state
before skipping or completing shutdown. Reboot eligibility is collected only
after the completed outcome and owned-start cleanup, on a positively running CT
with the existing marker. An initially stopped CT stays stopped; it is never
started merely for reboot. Requested reboots revalidate running state immediately
before the command. Marker existence uses a guest POSIX-sh payload emitting the
exact token present or absent with status0, separate from pct-exec transport status.
Every nonzero transport status fails; empty/malformed/multiple output, trailing
newlines and NUL bytes fail closed. Output is compared as data, never evaluated.
A target stopped since collection is skipped; failed/unknown
queries and reboot-command failures report their status and set ordinary failure.
The final summary follows those outcomes, and the updater-75/first-admission/
ordinary-failure priority is retained.
One script-owned terminal selector applies that priority to every exit after batch
work begins, including fatal backup, restoration and unrecoverable update failures.
Those failures still abort at their original point; they do not advance to later
targets, automatic cleanup or reboot handling just to select the terminal result.

`silent` is a returning same-shell command wrapper. Quiet command output goes to
the active log, and its exact status is available to `if`/`||` retry branches.
Unhandled failures still reach the framework ERR/errexit boundary. It scopes
`set` options with Bash `local -`, restores the caller's ERR trap (including an
absent trap), and does not disable the command's pipefail setting. Ordinary
variable/cwd/umask effects remain in the caller. This uses normal Bash conditional
semantics: functions must propagate intermediate failures themselves, and an
explicit `exit` or signal is not converted into a return. Verbose `$STD` remains
the existing empty-command passthrough; no telemetry/error-context global is added.
Consumers must not use an unchecked `$STD required_step && next_step` as fatal
sequencing: Bash suppresses ERR/errexit for the left side of `&&` in both modes.
Use ordinary sequential commands for required work, or explicit checked returns
when a consumer is intentionally conditional. Uninstall owners call hooks normally.
Intentional conditions, retries and best-effort `||` handling retain Bash semantics.

Each bundle carries its own **runtime context**, baked at build time from the
host shell: `APP`, `NSAPP`, `REPO_BASE`, and any `var_lxc_*` variables the
script has declared. Hooks may reference these directly. The context block
appears after `set -euo pipefail` and before the inlined framework files.

New update bundles also bake `LXC_SCRIPT_ID`, supplied explicitly from the literal
source footer through `build_container` and both initial/repair
`_prepare_container_bundles` calls. The bundle-owned validator accepts 1-64 ASCII
lowercase alphanumeric/dot/underscore/hyphen bytes, starting alphanumeric, without
a `.sh` suffix; malformed explicit tuples return 65 before productive work.
The ID is independent of APP/NSAPP and ambient/default `LXC_SCRIPT_ID` or
`var_lxc_*` values. It never renames maintenance, pending or backup ownership.
Old positional producers omit the field and remain unknown. This is declared
provenance, not authentication of arbitrary root-written code. Frozen bundles
are not automatically refreshed.

GPU context is also baked into every LXC bundle: `ENABLE_GPU`, `GPU_TYPE`
(a space-separated list of selected vendors), `INSTALL_NVIDIA_DRIVERS`, and
`CTTYPE`. Host passthrough classifies each DRM node by its sysfs vendor, includes
AMD's `/dev/kfd` when present, and offers multi-vendor and per-NVIDIA-card selection
(default/unattended: all). New mappings are deduplicated against existing entries,
and `devN` numbering continues after the highest existing index. `fix_gpu_gids` owns node
attributes through `pct set`, using container video/render GIDs with 44/104
fallbacks; failures warn. Guest permission setup only adds group membership and
does not chmod/chgrp mapped host devices.

Inside the container, `setup_hwaccel` uses mapped character nodes and DRM sysfs
vendors, filtered by the baked `GPU_TYPE`; PCI lookup only identifies the mapped
Intel GPU's subtype. It exports available userspace stacks in `HWACCEL_VENDORS`
and the preferred stack in `HWACCEL_VENDOR` (NVIDIA, AMD, Intel, otherwise none).
NVIDIA usability requires libcuda and any mapped NVIDIA node. A non-empty
`INSTALL_NVIDIA_DRIVERS` supplies the install choice; otherwise the existing
60-second prompt defaults to yes on empty input, timeout or EOF. Libraries are
installed when the resolved choice is `yes`. Optional GPU package/release
steps log directly to the active log and warn on failure rather than using
`silent()`. Intel OpenCL uses the IGC tag in compute-runtime's release
notes, never an unrelated latest IGC. AMD ROCm is only set up with mapped `/dev/kfd`.

The separate manual PVE hardware tool uses `tools/pve/gpu-nvidia.func` for its
NVIDIA branch. Checked driver/CUDA-capability reads, proc records, dialog membership
and character-device metadata precede config effects. Its existing 500/11 warning
thresholds require explicit consent for known older versions; unknown data fails.
CUDA capability does not establish an installed toolkit. The selected device minor
is independent of menu position, and sparse numbered nodes are eligible.

USB serial and all three manual GPU providers use `tools/pve/gpu-config.func`, one
configuration owner. Its checked `gpu_config_contents` emitter owns the writer
and character-metadata closure. Providers retain their public APIs; NVIDIA's
`nvidia_write_lxc_config` is a compatibility adapter, not another writer. The
caller separately checked-loads the common owner before selected GPU effects;
missing/partial support fails that feature without changes. `usb_write_lxc_config`
adds only the ttyUSB (188) and ttyACM (166) character majors and their optional
mounts. It never allows all devices or clears capability drops, and its nodes may be
absent until an adapter is plugged in.
The shared owner publishes active `lxc` pairs through native PVE config
lock/load/check/write APIs. Strict parsing, loss audits and native serializer
roundtrips must preserve unrelated active fields, foreign pair order, pending and
snapshots before publication. Duplicate singleton/section input, discarded active
snapstate, normalization loss (including referenced `unusedX`) and conflicting
mount destinations refuse specifically. Mount targets are rootfs-relative
`dev/*`; equivalent existing entries are reused. Checked CFS refresh and
raw/cached digest/semantic readback remain inside the lock. Write/readback failure
reports uncertainty without rollback. Failed/declined GPU targets, including
mixed-feature partial changes, never enter automatic reboot eligibility.
Requested reboots require a checked, positively running `pct status`; stopped CTs
stay stopped and apply configuration on their next start. Unknown/failed queries
and reboot failures remain errors without Restarted success. No/EOF requests no
lifecycle effect. The manual utility needs no scratch allocation or local EXIT
owner; the loaded framework retains its existing spinner cleanup.
This config outcome does not prove GPU operation, toolkit availability or per-card
security isolation; existing major-wide/DRM compatibility policy is retained.

The same shared GPU owner checks the configured unified device program rather
than the presence of an allow string. Its helper-local source-characterized
LXC 5/6/7 model resolves the PVE OS/common prelude, generated device/console rules
and ordered active suffix, including include and controller-clear behavior.
Global rules reset the surviving program; exact native access strings retain
replacement identity, and every nonempty r/w/m request mask is checked for actual
required character tuples. Missing allowlist rights may add the existing
major-wide rule when the native list is nonempty. An entirely empty native list
attaches no additional device program: mounts may be added, but no device grant
is appended. Ineffectual entries still activate the default program. This follows
LXC 5/6/7 `cgfsng.c:cgfsng_devices_activate` (7.0.0 lines 2972-2976), rather than
assuming the list's allowlist/denylist type alone establishes its default.
Already-permitted denylist devices need no ineffective
allow; foreign denial effects, including other minors affected by a broad grant,
cannot be neutralized. Foreign entries and global mode are never rewritten.
Native controller-list clears are resolved before preparing surviving device
values; a device-program reset cannot excuse an invalid surviving rule. Numeric
device fields retain native base-zero parsing, including leading-zero octal.
Typed structured `devN` deny-write constraints also forbid newly granted write
for that mapped tuple, including another minor sharing a broad grant's major.
Already-configured write is not a new relaxation. No global mode or grant shape
is changed to bypass a refusal.
Directory comparison distinguishes empty/nonempty activation only in allowlist
mode. Empty denylist and denylist with only ineffectual allows both permit all
devices at this layer, so their directory order does not cause a false refusal.

Policy dependencies are read-only, bounded regular files/directories or device
metadata, never special-file contents. Identity, bytes and membership are captured
and revalidated before publication and readback. Directory load order is not
assumed lexical: commuting transforms or bounded complete order exploration must
prove consistent policy; otherwise the exact dependency is refused. Missing
required files, cycles, unsupported/changing data and uncharacterized
loader-relative dependencies fail before publication. Native optional absent
directories remain captured, revalidated dependencies. External files are not
locked by the CT owner, so this is
configured consistency at validation time, not ancestor-BPF, DAC or future-start
permission proof. Native config/serializer/readback fidelity remains unchanged.
Included file lexing follows `parse.c:lxc_file_for_each_line_mmap` and
`confile.c:parse_line` with `string_utils.c:lxc_char_left_gc/right_gc`: CR/LF
parts, first-NUL termination and space/tab trimming. The native `devices` prefix
is classified without a suffix boundary; unsupported surviving controllers refuse
specifically. Control bytes in rendered active LXC pairs refuse before publication
instead of bypassing the device projection.

Native PVE startup applies pending deletions and whole-value replacements before
generating LXC config. Under the same lock, the owner compares the candidate's
consumed logical lxc/devN/ostype/unprivileged/console inputs with that pending
result. A material change refuses with the exact key; unrelated pending, proven
no-ops/defaults and snapshots remain unchanged. Comparison uses the candidate:
adding lxc can make a previously vacuous pending deletion effective. The owner
never invokes side-effecting apply-pending or edits the pending section.

Optional NVIDIA helper transport/source failure is isolated from other features.
The component-owned checked `nvidia_helper_contents` emitter supplies its complete
runtime function/dependency closure, including `msg`, rather than caller prefix
discovery. It emits definitions only, without imported state, descriptors,
initialization or traps. A strict child must finish both sourcing and emission
before import; missing emitter, emission failure/early exit or empty output leaves
NVIDIA unavailable. Older helpers without this emitter do not satisfy the ABI:
selected NVIDIA reports the unavailable helper while unrelated features continue.
Stale required public functions are removed before loading; partial output cannot
borrow them. NVIDIA availability is guarded and its required API is checked when
selected. Intel/AMD passthrough success is
recorded before the returned tool-stage result, so a tool failure retains known
partial changes and excludes that CT from automatic restart.
Intel/AMD now submit active config requests to the common owner with checked
actual character tuples. AMD does not infer KFD major238; Intel keeps its exact
framebuffer-minor and DRM major-wide shape. Their actual providers explicitly
return config, transport and required child package failures even under conditional
callers. A typed OS-probe value is separate from pct status: transport/grep errors
are not non-Alpine. Intel's intentionally optional group failures warn; AMD's
required group failures return nonzero. Package names remain unchanged.
Intel repository enablement uses native APT source identities and verified archive
metadata, not a legacy-file assumption or a fixed-release repository template.
Only missing supported components are appended to active configured Debian/Ubuntu
entries; URIs, suites, source options, disabled entries and operator fragments are
preserved. Native APT validates the complete projection before publication, and
source aliases are resolved with captured link/directory identities. A Linux
metadata-only inode pin precedes regular-file byte reads; special targets are
never opened for I/O. Sufficient sources may be symlinked or hardlinked. Needed
edits preserve the alias and resolved target ownership/mode/xattrs; hardlinked
write targets and multiply named source targets refuse with the exact path.
Per-source publication prepares the candidate at a private mode0700 same-filesystem
`.gpu-intel-recovery.XXXXXXXX/source`, then uses Linux renameat2 RENAME_EXCHANGE:
the live path is never removed, and that recovery pathname atomically receives the
actual displaced inode. An exact recovery intent is emitted before exchange; the
operand/directory are never registered for automatic cleanup, including publisher
death or normal exit before readback. The native ABI is checked, and a private
same-filesystem exchange probe must succeed before live publication. Unsupported
architecture/kernel/filesystem refuses without a two-step fallback. Conflicts
fail with possible partial-change and exact recovery-path diagnostics, without
automatic exchange-back/restore over another writer. The original inode retains
operator ownership/metadata even after success and is not automatically removed:
an uncooperative editor may still hold it open.
This bounded recovery custody does not promise a lock against other writers or
an all-source transaction. Both index refreshes require Error-Mode=any before
package installation, so a transient second refresh cannot admit stale indexes.
Sufficient configured repository versions are a no-op; an installed-only package
does not count as configured source support. Unknown/custom archives are
not replaced with foreign repositories; real read/parse/update/package failures
remain failures. Debian requires non-free for the media package; Ubuntu uses
universe/multiverse. Repository component enablement does not manufacture an
unavailable package: the unchanged intel-opencl-icd requirement has no candidate
in current trixie metadata and must retain its genuine APT failure there.

`header_info` is not a lifecycle hook — it's a display hook invoked by
`render_header()` early in the bootstrap (after `color` / `vm_init_colors`,
before `catch_errors`). If the script defines `header_info()`, the
framework's `render_header()` dispatches to it; otherwise a generic
fallback (`header_info_fallback()`) displays the app name.

Screen clearing belongs to core's `terminal_clear()`. It returns 0 without output
when stdout is not a TTY or TERM is unset, empty or `dumb`. For a usable stdout
terminal it invokes the external `clear` command, treating missing executables,
unsupported terminfo and other cosmetic failures as nonfatal and suppressing only
that command's stderr. It does not set TERM, alter options/traps or mask productive
command failures. Custom headers and menus use this same boundary after core is
loaded. PVE scripts load their existing bootstrap before their first header;
the cron manager declares its custom banner first and renders it after bootstrap.

Core also owns the single `msg_menu` implementation beside its display helpers.
Creator code loads core, and both frozen LXC/addon inventories already inline it;
guest update hooks therefore receive the same menu without bundling build.func.
The first supplied tag is the default, including nonnumeric tags. `PHS_SILENT=1`
returns it without terminal input. Interactive display/read uses `/dev/tty` while
selected stdout remains available to command substitution; empty, invalid and
timed-out input retain the existing default behavior and diagnostics.
`maintenance-update-menu/fixture` checks discovered source callers and actual
cold bundles with controlling-PTY input, status and pending/retry observations.
Existing installed bundles receive these bytes through their existing explicit
refresh owner; moving the shared definition does not refresh them automatically.

### 3.2 Addon — `misc/bootstrap/addon_lxc`

The addon shim runs INSIDE an existing LXC container. Every line is a source,
a guard, or a framework function call:

```bash
source addon_lxc.func
declare -F _addon_bootstrap || FATAL
_addon_bootstrap "$@"
```

Ordering notes:

- A script-defined `header_info()` survives framework sourcing: `core.func`'s
  same-named fallback stub is guarded (`declare -F` check), so
  `render_header` dispatches to the script's ASCII art.
- Every maintained source footer passes `--script-id <literal-stem> -- "$@"`.
  The entry admits root/LXC context and binds identity before initialization.
  Maintenance/installed identity remains `file-browser` for source `filebrowser`
  and `mqttx-web` for `mqttx`; other source stems are unchanged keys. NSAPP is
  explicitly rebound, not inherited from another app or derived from display text.
- The entry loads the definition-only bundle owner, prepares the CT's selected
  temporary root, fetches and syntax-checks the shared addon inventory, then checks
  required function APIs. `install.func` supports a scoped definition-only load;
  ordinary source callers retain its initialization behavior. Only after API
  admission does the entry initialize logs/traps, detect OS and render the header.
- `source <(curl …)` via process substitution swallows curl failures (empty
  input sources cleanly). The `declare -F _addon_bootstrap` check turns a silent
  empty-source into an explicit fatal error.
- The script itself must ensure `curl` exists before the bootstrap line
  (containers may lack it). This is the one per-script preamble block —
  everything else is framework-owned.

#### Hooks owned by framework functions

| Hook | Owner | Runs |
|------|-------|------|
| `header_info` | `render_header` (dispatches to script's art or fallback) | Container, early |
| `install_script` | `addon_run_install` (mandatory) | Container, install path |
| `post_install_script` | `addon_run_install` (optional) | Container, after install |
| `update_script` | bundle `/usr/local/sbin/update_<slug>` | Container, on demand |
| `uninstall_script` | bundle `/usr/local/sbin/uninstall_<slug>` | Container, on demand |

`update_script`/`uninstall_script` are also reachable through
`addon_guard_installed` when the installer is re-run on a container that
already has the addon (menu dispatches via `exec` into the on-disk bundles).


### 3.3 PVE — `misc/bootstrap/pve`

**TBD** — see migration plan.

### 3.4 VM — `misc/bootstrap/vm`

The shim downloads `core.func`, `error_handler.func`, `tools.func` and `vm.func`
completely and checks their syntax before it sources any of them, so a failed
download cannot stop a run halfway through creating a VM. It does not load
`build.func`, which belongs to LXC. Then it calls `_vm_bootstrap`.

| Hook | Runs |
|------|------|
| `header_info` | Early, through `render_header` |
| `pre_build_script` | Menus: sets the `VM_*` settings. A nonzero status ends the run |
| `post_install_script` | Last, after PVE confirmed the VM's status |

## 4. Install path

### 4.1 LXC install path

Waterfall diagram (time flows top to bottom, host left / container right):

```
HOST                                       | CONTAINER
                                           |
CT script begins                           |
  declares APP, var_*, install_script      |
  declares optional hooks                  |
                                           |
source bootstrap/lxc                       |
  source build.func                        |
  assert install_script defined            |
  variables, color, catch_errors           |
                                           |
start                                      |
  → setup_script (whiptail menu)           |
  ← collects CTID, settings                |
                                           |
build_container                            |
  → pre_build_script    ◀ USER HOOK        |
  → pct create   ──────────────────────────→ container exists
  → pct start    ──────────────────────────→ container running
  → install base packages via pct exec ────→ base ready
  → compose install wrapper from           |
      declare -f install_script            |
  → compose update + uninstall wrappers    |
   → pct push wrappers ─────────────────────→ receiving temporary root
                                           |
  → lxc-attach run install wrapper ────────→ wrapper runs:
                                           |   source framework files (re-curl)
                                           |   setup container basics
                                           |   install_script   ◀ USER HOOK
                                           |   motd_ssh, setup_lxc, cleanup_lxc
                                           |   write failure flag on error
  ←───────────────────────────────────── returns
  → check flag                             |
  → post_build_script  ◀ USER HOOK         |
                                           |
complete_install                           |
  → query container for IP ────────────────→ responds
  → set PVE description ───────────────────→
  → post_install_script  ◀ USER HOOK       |
  → msg_ok "Completed Successfully!"       |
                                           |
DONE                                       |
```

#### 4.1.1 Host setup

The CT script runs on the Proxmox host. By the time bash reaches the
`source bootstrap/lxc` line at the bottom of the script, the user's
`install_script` and any optional hooks are defined in the running shell.
From there, the shim's job during host setup is to load the framework and
prepare global state for the rest of the install path.

It does this in three moves. First, it sources `build.func`, which is the
LXC framework's main file — and which, as a side effect of being sourced,
pulls in several smaller framework files and runs setup code. Second, it
sanity-checks that the user actually defined `install_script`; without
that function there is no app to install, so the shim fails fast. Third,
it runs three framework calls that set up the global state the rest of
the install path relies on: normalized application identifiers, color and
message-glyph vars for terminal output, and strict-mode error traps.

When this stage ends, the host shell holds: the user's hook functions,
the framework's helpers, and the global vars (APP, NSAPP, SESSION_ID,
color vars, etc.) that downstream stages will read.

#### 4.1.2 `start` dispatch

After host setup, the shim calls `start`. This is the install path's
first conditional branch. The shim doesn't know whether the user is
creating a new LXC or updating an existing one — that's `start`'s job.

`start` detects context by checking whether the `pveversion` command
exists. On a Proxmox host it does; inside an existing container it
doesn't. Two outcomes:

- **Host context**: `start` runs the menu function (`setup_script`),
  which presents the whiptail UI and collects settings. Control returns
  to the shim.
- **Container context**: `start` runs the update flow (silent or
  interactive), calling the user's `update_script`. The script exits
  there; control never returns to the shim.

From the shim's perspective, `start` either returns (install path
continues) or the script exits. No return value is inspected.

#### 4.1.3 `setup_script` and the whiptail menu

After `start` decides the install path, control passes to `setup_script`.
Its job is to collect every parameter the LXC create command needs:
container ID, hostname, storage, disk size, CPU/RAM, network, password.

A whiptail menu offers a top-level choice — Default Install (use the
script's declared `var_*` defaults), Advanced Install (~30 dialogs for
individual settings), or User Defaults (re-use a previously-saved set).
Each option populates the same set of global variables; only the source
of the values differs.

When `setup_script` returns, the host shell holds a fully-populated set
of container settings the next stage will consume.

`var_onboot` is a host-only string setting: `0` or `1`, default `1` for unset
or empty input. Invalid environment values stop settings resolution; invalid
defaults-file values retain the loader's warn/ignore behavior. User defaults
only fill absent variables; forced app defaults still replace existing inputs.
The 29-step advanced wizard retains autostart through back navigation and saves
an explicit `0` without dropping it. `ONBOOT` supplies the single `-onboot`
option reused by every creation retry. This controls startup at Proxmox host
boot, not the immediate start needed for installation. Existing LXC updates,
guest bundle context and VM creation are unchanged.

#### 4.1.4 `build_container` orchestration

This is the install path's main work. `build_container` takes the
populated settings and the user's hook functions and produces a running
LXC with the app installed inside.

Stages, in order:

1. Optionally invoke the user's `pre_build_script` on the host. Then admit the
   resolved `BRG` as an existing Linux or Open vSwitch bridge and `ONBOOT` as
   exactly `0` or `1`, before composing net0 or performing creation effects.
   Failure names the selected value and stops; there is no downstream bridge
   substitution. Early preflight reports bridge inventory only, since settings
   and the hook have not run yet. The advanced chooser uses the same inventory.
2. Compose the full `pct create` argument string from settings
   (network, cores, memory, storage, features, and so on).
3. Run `pct create` to instantiate the container. If the template
   isn't cached locally, download it first.
4. Start the container, wait for network connectivity.
5. Install base packages inside the container via `pct exec`
   (bash, curl, sudo, jq, etc. — distro-dependent).
6. Build self-contained bundles via `build_bundle()`:
   - **Install bundle** (default `/tmp/install-bundle.sh`): inlines all 6
     framework `.func` files + `install_script` hook + install
     pipeline. Self-destructs on completion via `trap ... EXIT`.
   - **Update bundle** (`/usr/local/sbin/update`): inlines framework
     + `update_script` hook. Persists for future updates.
   - **Uninstall bundle** (`/usr/local/sbin/uninstall`): inlines
     framework + `uninstall_script` hook. Self-destructs on success.
7. Push all bundles into the container via `pct push`.
8. Execute the install bundle via `lxc-attach`.
9. Check the failure flag that the bundle writes on error.
10. Invoke the user's `post_build_script` on the host.

Creator-side staging, pulled/capture logs and framework-cache allocation use
`${TMPDIR:-/tmp}`. The cache owner computes one root/session path for both its
fetch and later inlining reads; changing TMPDIR does not reuse another root's
bytes. Each sender bundle and addon staging directory is privately allocated,
and cleanup removes only that owned staging artifact.

Template-cache coordination is persistent metadata, independent of those temporary
roots. `_template_prepare_archive` resolves the selected storage/name afresh and
uses checked native `pvesm list --content vztmpl` storage activation to prepare
the configured cache parent. It never creates a guessed directory on an inactive
storage mount. `_template_lock_acquire` keys one empty lock inode by that parent's
device/inode and the archive basename (SHA256 for a bounded filename), under
`/var/lib/scripts-underground/template-locks`. Symlink/bind aliases of one cache
therefore serialize together; different cache directories or names remain independent.
The directory must be root-owned, private0700 on disk, with root-owned ancestors
that are not group/world-writable;
existing incompatible paths are refused, never chmodded. Lock paths
must be nonsymlink regular root-owned0600 files with one link and zero bytes. The
append-open descriptor and path identities are checked before real flock waits.

Initial classification, removal, downloads, final archive/list validation and the
openEuler patch all belong to this owner. Repair and local fallback resolve and
re-acquire their target, then recheck after waiting; a competing creator's valid
publication is reused. Selection/operator prompts and LXC-stack upgrades happen
outside the hold. Every `pct create` runs after release and uses its own PVE lock.
The existing ten30-second waits remain bounded; timeout diagnostics show kernel
holders instead of advising inode deletion. Lock files are never unlinked for
mtime, waiter timeout, ERR, EXIT or process failure. Generic EXIT does not own a
caller variable named `lockfile`; resource owners retain their own cleanup.

Template names must match `^[a-zA-Z0-9][a-zA-Z0-9._+-]*$`; invalid names or an
unavailable resolved cache parent fail220. Archive symlinks and nonregular or
unreadable archives are refused with221, without following or replacing their
targets. Refusals identify the offending path and condition. The prepare owner
classifies failures at its safety/archive boundary through a checked caller output,
independently of native status numbers. Resolve/storage-preparation/namespace/lock
failures remain fatal. A non-local repair producer or archive-validation failure
skips pct reuse of those known-invalid bytes and enters the existing checked local
fallback; local repair and failed fallback retain their exact terminal status.
A producer returning200 therefore does not masquerade as a lock refusal, and a
real lock refusal cannot be swallowed into fallback. Initial download exhaustion
remains222 and failed final storage-list validation223.

The cache owner stops an existing spinner before opening its descriptor and uses
non-spawning progress messages during the hold. Synchronous archive producers and
validators deliberately inherit the FD: if the launcher dies, a surviving producer
keeps protection until its work ends. Normal release closes the owner's FD after
those children complete; kernel closure handles failure/death. A background UI
process must never inherit this descriptor. This protocol is host-local and does
not coordinate with other PVE nodes or already-running old-version creators.
Drain those old creators before deploying the new namespace; no legacy temporary
lock cleanup or compatibility acquisition is attempted.
Keys identify the active local mount instance: a remount may create new metadata,
and separately mounted exports with different device identities do not share keys.

Creator and receiver temporary roots are different filesystem contexts. LXC
bundles still discard inherited creator TMPDIR. An explicit `var_lxc_tmpdir`
uses the existing baked `var_lxc_*` context to select the receiving root before
framework initialization. `build_container` creates that root when selected and
uses the same install-bundle path for push and execution, including the in-place
retry. The explicit value must be an absolute, non-root normalized path: no empty
components, trailing slash, dot/dot-dot components or newline/carriage-return/tab.
Spaces are supported. `_validate_lxc_tmpdir` checks this lexical contract without
inspecting the creator's filesystem. `_prepare_lxc_tmpdir` walks components using
Bash builtins and rejects existing or dangling symlink components before any
creation, without requiring GNU `realpath -m` on Alpine. It creates missing
receiving intermediate directories with mode0755 and only the selected leaf with
conventional shared sticky mode01777. An app user can create leaf tempfiles but
cannot replace a removed leaf through a writable new parent. Preparation preserves
every existing directory's metadata. Existing selected paths must already let
the intended app users traverse/write them; preparation does not chmod user paths.
The same helpers run remotely before installer publication and in every generated
install/update/uninstall prelude, before any library source-time effects or logs.
This recreates an explicit temporary directory removed between invocations.
Invalid values exit65 before receiving effects; creation failures retain their
native status. With no override the receiving default remains `/tmp` and creator
TMPDIR is discarded without introducing a new inherited-environment policy.

The receiving context is established before the creator runs any package or bootstrap
command in the CT, not only at bundle preparation. `_prepare_receiving_context` checks
the lexical value on the creator, then runs the canonical preparer in the CT's `/bin/sh`
(Alpine's ash included, before Bash exists); its status is fatal and exact, before any
package, mirror or optional `|| true` site. `_receiving_exec` then runs each initial,
mirror-retry and in-place repair package command through `exec`, so argv, `sh -c`
positionals, stdin, output and status are unchanged; it discards only the creator's
TMPDIR and selects the prepared root (an empty override selects none). The validator,
path preparer and `_receiving_context_contents` emitter are one POSIX-shell body shared
with every generated bundle prelude and `_prepare_container_bundles`; inert probes are
not wrapped and the creator's own TMPDIR is never modified. The independent cron OS
updater has no per-CT context interface and is not covered by this boundary.

`_prepare_container_bundles` explicitly checks root preparation, every bundle and
the command aliases for both initial creation and repair. Initial preparation
retains normal framework error handling. After the user chooses in-place repair,
a preparation failure reports its exact status and exits preserving that existing
container, without stale execution or re-entering the host's timed removal prompt.
Only container execution is placed in the status-capture section. Addons stage
within their current container's selected TMPDIR.

APT mirror failover has Debian and Ubuntu catalogues only. The pre-bundle base
stage and `pkg_update` capture the initial APT status, then positively classify
the `ID` read from the container's current os-release (an inherited `ID` is
cleared first) before any source rewrite, list wipe, By-Hash setting or
prompt. Any other ID (for example Devuan) or an unreadable ID returns or exits
with the original status and unchanged sources. The base stage passes its
classification to the remote payload, so its exhausted-mirrors status 2 stays
distinct. The existing `debian.sources`/`sources.list` rewrite scope is
unchanged; other source layouts are not claimed.

Alpine's repository branch comes from the receiving template's native
`VERSION_ID`, never from a moving distribution alias. Core owns one POSIX-shell
policy and checked emitter, shared by the creator's pre-Bash setup, package
helpers and frozen update runner. Fresh setup writes `v<major>.<minor>` main and
community sources. Mirror fallback changes only the URL host in literal active
declarations whose every component is a native index, retaining all other source
bytes, including scheme, port, branch, components, tags and final-newline state.
Set lines and non-native declarations are untouched. A declaration containing any
dollar byte or mixing native and non-native indexes is never rewritten. If it
carries a native index, the mirror attempt refuses with its file and line before
any publication; it cannot report a successful fallback over unchanged sources.
Before package updates/upgrades or app update admission, a configured native
branch different from the installed branch (including `latest-stable` or `edge`)
refuses with the installed/configured state, without changing repositories or
pending bytes. Direct-apk app hooks cannot bypass the terminal runner's check.
No release migration is selected implicitly, including on already-drifted CTs.
Existing frozen commands are not refreshed by a framework source update.
An application can opt in to explicit receiving-side publication on its
current-source update path (see section 4.1.7); ordinary frozen execution is unchanged.

The same parser owns the effective apk inventory: main file first, then the
sorted union of non-hidden `.list` names in `/etc/apk/repositories.d` and
`/lib/apk/repositories.d`. `/etc` wins equal names, including empty files and
`/dev/null` masks. Variables cross file boundaries in this order. Only `${...}`
substitutes; other dollar bytes remain literal. Assignments expand before the
`set -default` decision. Optional types/tags, original-token index inference,
space-only component splitting and index deduplication follow native apk.
Inline `#` tokens are components, not comments. Mirror fallback never materializes
expanded records back into source syntax, preserving non-recursive expansion and
per-component authority instead of trying to serialize those semantics.

All shell-provided policy values enter awk through invocation-scoped environment
assignments and ENVIRON, never escape-decoded `-v` values. File operands are
asserted absolute or `./` prefixed, so equals and leading-minus basenames remain
data. Newline-bearing inventory filenames refuse before line-delimited discovery
or any fresh/publication write; backslashes are preserved. Each mirror writer
checks target operand membership and exact consumed/emitted record counts, closes
its owned stage, then emits a completion receipt. The caller requires that exact
receipt and refuses an empty stage for a non-empty source before publication.
Producer status0 alone cannot certify complete output. No new executable
dependency or multi-file transaction is introduced.

The private `project` action observes that native inventory without admission or
rewrites, including native partial-file parse behavior. Product admission is
deliberately stricter: a malformed/unresolved file refuses65 instead of treating
native partial consumption as the intended configuration. Native source paths
must select the installed branch both lexically and after percent decoding and
origin-style dot-segment resolution. Escaping the Alpine path or selecting a
different branch refuses65 before package, hook or pending effects. Safe dot
segments and unrelated vendor sources remain admitted; accepted path bytes are
never normalized during fallback.

`tests/native-alpine-repositories.test.py --ctid 3201 --workspace
/home/builder/work/core-alpine/native-oracle --source <frozen-source>` runs
explicitly inside DO VM `scripts-underground-proxmox-core-alpine` (SFO3), with
disk-backed TMPDIR. It compares the emitted ash/BusyBox-awk parser against the
installed native apk in its owned Alpine CT, checking explicit index identities,
actual HTTP requests and the origin-resolved paths. It also checks exact written
files and native requests after mirror success or refusal. It retains per-case JSON;
native exit0 alone is not proof of a complete inventory. Ordinary fixture suites
do not require pct or that CT. The oracle currently records apk3.0.9; reference
source provenance (v3.0.0 and master) is not a claim of identical binary sources.

`pre_build_script` and `post_build_script` are the only user hooks
called from inside `build_container`.

`create_lxc_container` owns creation only, never after-install hook dispatch.
Normal install and successful in-place package repair converge on
`_finish_container_build`, which restores strict error handling and calls the
optional post-build hook normally before finalization. Recursive verbose, OOM
and DNS rebuilds return immediately after the inner build completes: only that
successful inner owner dispatches the hook. Failed install/preparation paths do
not dispatch it. Creator and hook stage calls must not be conditional operands:
Bash would suppress errexit through their bodies and could turn a failed required
operation into later success. Hook failures retain the existing ERR boundary and
prevent description/post-install completion.

`complete_install` establishes address readiness again after the hook, since a
legitimate hook can restart the CT. It shares the initial startup path's exact
address-wait implementation, 20 attempts, one-second sleeps and timeout exit1.
Only a ready address reaches description and access-URL publication; timeout
prints the existing startup diagnostics, never a partial URL or success.
Failed address probes are retryable observations within that same wait, not
fatal stage calls. Both families clear failed probe output; IPv6 addresses still
under DAD or marked dadfailed are not ready. Exhaustion retains the existing
timeout diagnostics and exit1. Repair emits no installation completion before
this finalization boundary. Optional verbose create diagnostics restore tracing
and retain their owning failure branch's exit209 even when the diagnostic fails.

#### 4.1.5 Bundle composition

The user's hook functions (`install_script`, `update_script`,
`uninstall_script`) are bash functions defined in the host shell. They
must execute inside the new LXC, in a different bash process spawned via
`lxc-attach`. Bash function definitions don't cross process boundaries —
the framework must transport the function bodies explicitly.

The `build_bundle()` function in `misc/bundle.func` assembles each bundle:

1. **Cache framework libs on the host** (once per session):
    `core.func`, `error_handler.func`, `install.func`, `tools.func`, `github.func`,
    and `ssh-access.func` are
    fetched from `$REPO_BASE` and verified (size > 100 bytes, sentinel
    functions present).

   `bundle.func` owns the ordered library inventory, fetch validation and library
   inlining for both delivery adapters. Its `lxc` profile selects these five files;
    `addon` uses the five common libraries plus the repository's `addon_lxc.func`,
    not `ssh-access.func`.
   Invalid profiles fail before fetching or emitting any library content.

2. **Inline everything into a single script**:
    - Shebang, `set -euo pipefail`, minimal PATH and receiving temporary context
    - Baked app/`var_lxc_*` context using `printf %q`
     - All selected framework `.func` files, verbatim, between `# ═══` markers
   - Sanity checks that the expected sentinel functions loaded
   - `load_functions`, `catch_errors`, `color`
   - `declare -f <hook>` — the function body extracted via `declare -f`
   - Role-specific pipeline and footer:
     - **Install**: `trap 'rm -f "${BASH_SOURCE[0]}"' EXIT` +
       `setting_up_container`, `network_check`, `update_os`,
       `install_script`, `motd_ssh`, `setup_lxc`, `cleanup_lxc`
     - **Update**: `run_update_script "$@"` (calls `update_script`) — no self-destruct
      - **Uninstall**: normal `uninstall_script` call under existing ERR/EXIT
        handling, then success-only removal of commands/markers

3. **Push into the container** via `pct push` and set the execution mode.

The builder owns its private sender artifact. `_write_bundle` checks every
producer operation explicitly (including each library read, context write and hook
definition), even if the public builder is called in an `if`/`||` context.
Any writer failure returns its original status, removes that owned artifact and
prevents publication. No compound-block errexit assumption or new trap owner is
used. Successful publication and push/chmod failures also remove the sender file.
The LXC receiver also allocates an owned same-filesystem stage: push writes there,
mode is checked there, and atomic rename publishes the complete command. Failed
parent creation prevents receiving allocation and preserves its native status.
Both LXC and addon publishers create the command's missing destination parents
before staging; existing directory metadata is not changed. Minimal templates
therefore need not provide `/usr/local/sbin` before command publication. Failed
partial transport, mode-setting or rename preserves the previous receiving bundle
and removes the owned receiver stage. Persistent aliases are checked before their
corresponding bundle publication. This is per-command publication, not a transaction
across the install/update/uninstall set.

No network I/O happens inside the container for framework loading — all
libraries are already part of the bundle file. Each bundle is fully
self-contained once it leaves the host.
`install.func`'s bootstrap checks the existing `load_functions`/`catch_errors`
APIs and fetches only missing libraries. Connected and offline bundles therefore
retain the same inlined error/cleanup generation instead of replacing it with
the currently published library while loading.

##### Opt-in application SSH access

`ssh-access.func` is definition-only and owns the shared key picker, credential
validation, account-specific policy, and checked standalone command emitter.
The root setup is a compatibility caller of the picker; selecting an app key
does not alter root selections. Only originally bare public keys can be selected
or explicitly reused for app access. The legacy root installation output is not
evidence of bare provenance because it strips options from discovered entries.

An LXC source can declare the non-secret `var_ssh_access_account`. On the creator,
bootstrap collects access after ordinary settings and before creation. Explicit
`SSH_ACCESS_KEY_FILE` or `SSH_ACCESS_PASSWORD_FD` (FD above 2) supplies unattended
input; no input without a terminal or in silent mode defers access. The installed
root-run `configure-ssh-access ACCOUNT` is emitted without credentials and installed
through the opt-in install pipeline after app setup. Normal updates do not apply
access policy. No opt-in means no app dialogs, command installation or policy effects.
On host completion, `post_install_script` can read the scoped, non-secret
`LXC_SSH_ACCESS_MODE` (`key`, `password`, `both`, or `pending`). It does not need
to inspect credentials or SSH configuration to describe the result.

Access application runs after a successful install, before the post-build hook.
At that boundary the creator disarms broken-install CT removal. Access failure
retains the CT and native status, reports console recovery, and skips completion.
Two NUL-terminated stdin fields carry public keys and the password through the
existing receiving execution path. Credential bytes stay in non-exported,
trace-disabled processing and do not enter defaults, bundle context or argv.
The receiving helper takes a nonblocking exclusive lock on the root-owned SSH
configuration directory and holds it through activation. This serializes setup
commands targeting the same config, across accounts, not independent editors;
it is separate from the app maintenance lock used for updates. The helper
validates the account and checks `sshd -t`/effective policy
before credential effects, including checking that the actual listener uses the
validated configuration without command-line overrides. Socket restart also
checks the loaded start recipe and configuration inputs. The helper publishes an
account-specific `Match` block rather than rewriting global settings. Activation
requires replacement listeners for all previous endpoints after reload, or
checks their continued ownership after restarting only `ssh.service` on a positively identified session-preserving
socket topology. Unsupported policy/topology and partial failures are reported
as failures, not as ready access or a rollback. Effective policy is sampled locally;
it is not a guarantee about independently edited or address-specific policy.

An opted-in source can define `ssh_access_setup_script` only for its explicit
existing-CT setup action. The framework owns dispatch, the same fresh app
maintenance lock used by updates, and command publication. The source hook admits
its existing app and prepares dependencies; it is not baked into frozen bundles.
This route does not enter software-update admission, pending/force handling, or
successful-update cleanup, and it does not apply credentials.

#### 4.1.6 In-container execution and exit-flag check

The wrapper runs inside the container and either succeeds or fails.
The framework needs a reliable signal — `lxc-attach`'s exit code is not
always trustworthy across versions and container states.

The framework uses a sentinel file instead. The wrapper writes
`/root/.install-${SESSION_ID}.failed` if an error occurs. After
`lxc-attach` returns, the host-side code checks for this file and treats
its presence as a definitive failure, regardless of `lxc-attach`'s exit
code.

The wrapper writes the flag on any unhandled error (the wrapper runs with
error traps enabled from `core.func`/`error_handler.func`). Any future
modification to the wrapper prelude or postamble must respect this
convention — new error paths must write the failure flag to prevent
silently swallowed failures.

#### 4.1.7 Persistent update and uninstall bundles

While assembling the install bundle, `build_container` also assembles
update and uninstall bundles:

| Bundle | Destination inside container | Lifecycle |
|--------|------------------------------|-----------|
| Install | `${var_lxc_tmpdir:-/tmp}/install-bundle.sh` | Self-destructs on EXIT (success or failure) |
| Update | `/usr/local/sbin/update` | Persists — user runs it directly |
| Uninstall | `/usr/local/sbin/uninstall` | Self-destructs on successful uninstall |

The update bundle is a first-class command. The user triggers updates by
running `/usr/local/sbin/update` inside the LXC — no wrapper path, no
re-downloading the CT script.

`publish_lxc_update_bundle` is the receiving-side adapter for an explicit
current-source update that needs to replace a frozen command. It borrows the
current matching maintenance owner (or acquires it for publication in its own
subshell). Its caller supplies the literal source ID, decimal CPU/RAM requirements
and the `update_script` hook. Only public runtime context belongs in the hook and
baked `var_lxc_*` values. It uses the LXC inventory and producer in `bundle.func`
with a private framework cache, not the host delivery or addon path. A private
sibling must be nonempty, pass `bash -n` and have mode0700 before atomic rename.
It retains the exact root-owned `/usr/bin/update` symlink, refuses foreign names
and removes an alias it created if publication fails. Checked failure preserves
the previous command and its status, including under conditional callers.
Ordinary frozen runs do not fetch the producer to execute. Drain old unguarded
updates before cutover; an explicitly refreshed command is the retry path if
subsequent application work fails, not a rollback of that work.

For addons, the naming follows the same convention:
`/usr/local/sbin/update_<slug>` and `/usr/local/sbin/uninstall_<slug>`,
with the same lifecycle rules (update persists, uninstall self-destructs).
Both LXC and addon uninstall bundles preserve a nonzero hook return and retain
their command/marker on failure; they self-destruct only after a successful hook.
The hook call is never an `if`/`||` condition: Bash would disable errexit for its
entire body, allowing a failed ordinary `$STD` command to reach data deletion.
The existing `error_handler` supplies the fatal status, diagnostics and owned
spinner stop for failures, including an explicit nonzero hook return. Addon
installed dispatch uses `exec` into that normal bundle path.

Service-managing uninstall hooks use `svc_prepare_uninstall` from the existing
init abstraction. It is uninstall-specific; install/update `svc_stop`,
`svc_disable` and sibling semantics are unchanged. Checked systemd properties or
a completed OpenRC service list/state query establish presence before control.
Only verified absence/stopped/disabled states skip work. Query and stop/disable
failures keep their exact status, emit diagnostics and reach the plain hook's
existing error boundary before app/unit/config removal. OpenRC queries all verified
runlevel registrations and removes each before init-file deletion; query or control
failure is not absence. A systemd not-found inactive/failed tombstone is safe; a
not-found active unit still needs a checked stop. Known broken load or empty/bad
unit-file states do not replace the actual control outcome. Missing properties,
unknown/malformed states and failed queries fail closed. All helper locals use the
reserved `_svc_` prefix so caller outputs such as `state` remain caller-owned.
The `stop` action retains shared service
enablement, with an optional caller-owned prior-running output for Apache.
phpMyAdmin restores a previously running shared Apache before app deletion; it
does not start an absent/stopped shared server. Its dedicated Alpine Lighttpd is
stopped/disabled before removing the app configuration; shared PHP-FPM stays up.
Netvisor returns normally so successful command/marker cleanup remains owner-run.

New builds no longer stage legacy `_update.sh`/`_uninstall.sh` wrappers; they
push the persistent bundles directly. `setup_lxc` retains its compatibility
reader for such files in the selected receiving temporary root.

#### 4.1.8 Post-install hooks: `complete_install`

After `build_container` returns, the shim calls `complete_install`.
This function owns the finalization stage of the install path.

In order:

1. Query the container for its IP address (via `pct exec`), storing it
   in a global that user hooks can reference.
2. Set the container's description text in the Proxmox web UI (for
   visual identification).
3. Invoke the user's `post_install_script` — by convention this hook
   prints access URLs and credentials.
4. Print the final success message (`msg_ok "Completed Successfully!"`).

`post_install_script` is the only user hook from inside this function.
The shim never calls it directly.

### 4.2 Addon install path

Single-context path — everything runs inside the existing container:

```
addon script begins
  declares APP, var_addon_* config, hooks
  curl-ensure block (per-script transport preamble)

source bootstrap/addon_lxc
  source addon_lxc.func (definitions only), check _addon_bootstrap
  root/LXC admission, literal identity, shared TMPDIR preparation
  checked inventory fetch, parse and definition-only loading
  full entry API admission, then initialization and OS detection

addon_guard
  → root required; /proc/1/environ must contain container=lxc

addon_init
  → literal source ID selects the established APP_SLUG and NSAPP key

addon_dispatch
  → addon_guard_installed
      classify completed, broken-command and unmarked occupied state
      marker present → prompt [u]pdate/[x]uninstall/[a]bort
        (ADDON_ACTION env bypasses; non-interactive stdin aborts safely)
        u → exec /usr/local/sbin/update_<slug> with forwarded argv
        x → exec /usr/local/sbin/uninstall_<slug> with forwarded argv
        refresh → acquire owner, recover saved settings as data, republish only
        a → exit 0
  → addon_run_install
      acquire fresh maintenance owner and reclassify absence
      prepare/publish generated commands before app effects
      addon_baseline, execute_mandatory_hook install_script
      addon_assemble_bundles
        load bundle.func's content owner when not already available
        fetch the shared addon profile (including addon_lxc.func) to stage dir
        compose update bundle    → /usr/local/sbin/update_<slug>
        compose uninstall bundle → /usr/local/sbin/uninstall_<slug>
        alias both into /usr/bin (update-<slug>, uninstall-<slug>)
      addon_marker_write (checked atomic publication)
      execute_optional_hook post_install_script
      framework final completion message
```

Failure semantics: markers establish completion, not absence. Existing commands,
configured app paths, service files and package/binary evidence prevent automatic
reinstallation without a marker. Broken or unmarked installations require explicit
refresh/adoption. Refresh never calls install, sources an old executable or resets
app configuration: it decodes only the known `%q` declaration block and refuses
unknown, missing or conflicting saved settings. Surviving addon settings must
agree; generation metadata may differ after per-command publication. Pending-update
bytes are untouched by install/refresh/uninstall admission.
Refresh also preserves completion-marker bytes and existence: publishing commands
cannot certify a previously unmarked installation as complete. Unmarked state
remains an explicit adoption case, never an automatic reinstall.
All terminal operations use core's same fresh maintenance owner; exec dispatch
does not acquire a descriptor its destination cannot borrow. Old unguarded
generations must finish before relying on refreshed serialization. Per-command
atomic publication is retained, not promoted to a multi-command transaction.


### 4.3 PVE install path

**TBD** — see migration plan.

### 4.4 VM install path

Everything runs on the Proxmox host. `_vm_bootstrap` runs these steps in order:

| # | Step | Effect |
|---|------|--------|
| 1 | `vm_validate` | Requires a PVE host, root and amd64 |
| 2 | colors, `render_header`, `catch_errors` | Output and signal handling |
| 3 | `vm_generate_mac` | Sets `GEN_MAC` |
| 4 | `vm_setup` | Runs `pre_build_script`, then checks the settings and bridges |
| 5 | `vm_select_storage` | Sets `VM_STORAGE` |
| 6 | `vm_download_image` | Downloads and decompresses into a private directory |
| 7 | `vm_create` | One `qm create` with all options, then `qm resize` if the disk has to grow |
| 8 | `_vm_remove_image` | Deletes the download |
| 9 | `vm_start` | Starts the VM unless `VM_START=no` |
| 10 | `vm_complete` | Compares `qm status` with `VM_START`, runs `post_install_script` |

The first step that fails ends the run with its status. If `qm create` had not
succeeded by then, the download is deleted and no VM exists. Afterwards the VM is
kept, and the run names its ID and the image directory if that still exists.

With `VM_MEDIA=disk` the image becomes scsi0. With `VM_MEDIA=installer` scsi0 is
an empty disk and the installer image is scsi1; the boot order is `scsi1;scsi0`,
because SeaBIOS tries only the first hard disk. The installer therefore starts at
every boot until its disk is removed, with the command the scripts print. The
cloud-init drive is scsi2, on the controller every guest needs for its system disk.

## 5. Variable propagation

### 5.1 LXC

#### Script-level variables

Every CT script declares resource defaults with the pattern
`var_cpu="${var_cpu:-4}"`. This is the contract between the script author
and the framework: any value that the framework may need to read uses
`${VAR:-default}` so callers can override it via the install one-liner or
the shell environment. Values outside this convention — private helper
variables like `DEFAULT_PORT` and `SRC_URL` — are the script author's own
concern and the framework ignores them.

The framework reads these variables during the `variables()` call. The
names that follow the `var_*` convention are consumed for container
creation (CPU, RAM, disk, OS type, version), PVE description (tags),
and the install wrapper. What the framework does internally with each
variable is the framework's concern; the script author's only obligation
is to declare them correctly.

#### Framework normalization

The `variables()` call transforms the user-declared values into
identifiers that the framework uses across stages. The most important is
`NSAPP` — a normalized form of the application name (lowercase, no
spaces, e.g. `APP="AFFiNE"` → `NSAPP="affine"`). This naming is applied
to the container's hostname and the pre-staged wrapper filenames.

Other derived values include `SESSION_ID` (an 8-character random session
identifier used for temp filenames and the failure flag file) and
`var_install` (the install wrapper name, computed as `${NSAPP}-install`).

These identifiers are computed once from the user-declared values at the
beginning of `variables()` and shared globally across the framework for
the rest of the install path.

#### Host-to-bundle transfer

All values that the container needs are baked into the bundle at
composition time on the host:

- **Framework libraries** — the full text of `core.func`,
  `error_handler.func`, `install.func`, and `tools.func` is inlined
  verbatim into the bundle. No re-fetch occurs inside the container.

- **Hook functions** — extracted via `declare -f <hook>` and appended
  as literal function definitions.

- **Host-derived values** — any `$REPO_BASE` reference used by the
  hook or install pipeline is expanded to its literal URL at bundle
  composition time. The container never needs to resolve the variable.

The bundle is fully self-contained once it leaves the host. The old
split (bake-in vs. re-curl) is eliminated — everything is baked in.

#### In-container environment

When `install_script()` runs inside the LXC, it executes inside a bash
process that has already sourced all 6 inlined framework libraries (the
bundle's preamble). All standard helpers are available: `$STD`,
`msg_info`, `msg_ok`, `msg_error`, `catch_errors`, `color`, and more.

State flows back to the host via the failure-flag file convention.
If an error occurs inside the container during the install, the bundle
writes `/root/.install-${SESSION_ID}.failed`. The host checks for this
file after `lxc-attach` returns and treats its presence as definitive
failure regardless of the attach's exit code.

The install bundle self-destructs on any exit (success or failure) via
`trap 'rm -f "${BASH_SOURCE[0]}"' EXIT`, so no host-side cleanup is
needed for the install artifact.

### 5.2 Addon

#### Script-level variables

- **`APP`** - required display label. Literal source identity selects the stable
  `APP_SLUG`/`NSAPP` key independently; labels do not rename installed commands.
- **`var_addon_*`** — bundle-consumed configuration. Declared as
  `var_addon_x="${var_addon_x:-default}"` so values are overridable from the
  environment AND baked into the update/uninstall bundles. The whole set is
  captured at install time via `compgen -v var_addon_`.
- **Plain globals** — install-time cross-hook state (e.g. a chosen port set
  by `install_script` and printed by `post_install_script`). Both hooks run
  in the same shell, so ordinary globals suffice; they are NOT baked into
  bundles.
- No `var_cpu`/`var_ram`/`var_disk`/`var_os`/`var_version` — addons don't
  size containers.

#### Framework-provided state

`detect_os` (run by install.func's `_bootstrap` at source time) provides
`OS_TYPE`/`OS_FAMILY`/`OS_VERSION`/`PKG_MANAGER`/`INIT_SYSTEM`; `get_lxc_ip`
provides `LOCAL_IP`. Scripts branch on `OS_FAMILY`/`INIT_SYSTEM` instead of
re-implementing OS detection.

#### Bundle baking

Each bundle carries, after its `set -euo pipefail` + PATH header:

1. **Context block** - `APP`, `APP_SLUG`, explicit `NSAPP`, `ADDON_SCRIPT_ID`, `REPO_BASE` and
   every `var_addon_*` variable, emitted with `printf %q` (same pattern as
   the LXC `build_bundle`).
2. **Framework libraries** — all 6 `.func` files inlined verbatim. The
    embedded install.func is definition-loaded before checked runtime init;
    its initializer retains the already inlined core/error APIs.
   It therefore keeps the frozen generation both online and offline.
    Assembly loads `bundle.func` only when producing commands, not while those
    frozen commands run. Both profiles use its shared content producer, inventory,
    receiving preparer and root execution prelude. Missing/empty HOME, USER and
    LOGNAME receive root defaults; legitimate supplied values remain unchanged.
    Addons honor same-CT TMPDIR, with saved `var_addon_tmpdir` taking priority;
    LXC continues discarding its foreign creator TMPDIR. Selected roots are
    prepared before source-time effects, including when removed between calls.
3. **Hook body** — `declare -f <hook>`. Only the named function is copied:
   hooks must be self-contained (framework helpers OK, script-local helpers
   are NOT available).

Uninstall bundles additionally remove: themselves (resolving the
`/usr/bin/<alias>` symlink via `readlink -f`), the sibling update bundle,
both `/usr/bin` aliases, the install marker, and the now-empty marker
directories.

Addon serialization follows the same explicit checked-producer contract as LXC.
`_addon_bundle_contents` checks every producer even under conditional callers;
`_addon_bundle_write` owns a private same-filesystem stage, checks mode and alias,
and atomically renames completed bytes over the command. Generation, write,
chmod, alias or rename failures preserve the previous valid bundle and exact
status, removing the owned stage. The fetch-stage owner similarly removes its
own directory and propagates failures. No live-file truncation, shared temp sweep,
new trap owner or multi-artifact transaction engine is involved.


### 5.3 PVE

**TBD**

### 5.4 VM

`pre_build_script` sets these variables. They are plain values, never pieces of
`qm` options. `vm_check_settings` fills in the defaults and refuses other values.

| Variable | Values | Default |
|----------|--------|---------|
| `VM_VMID` | VM ID | required |
| `VM_URL` | Image URL, may be xz or bzip2 compressed | required |
| `VM_MEDIA` | `disk` (installed system) or `installer` (ISO) | `disk` |
| `VM_MACHINE` | `pc` (i440fx) or `q35` | `pc` |
| `VM_CPU` | `kvm64` or `host` | `kvm64` |
| `VM_BIOS` | `ovmf` or `seabios` | `ovmf` |
| `VM_OSTYPE` | PVE OS type | `l26` |
| `VM_CORE_COUNT`, `VM_RAM_SIZE` | Cores, MiB | `2`, `2048` |
| `VM_DISK_SIZE` | `<n>G` | `10G` |
| `VM_DISK_CACHE` | `none` or `writethrough` | `none` |
| `VM_HN` | VM name | `vm` |
| `VM_BRG` | Bridge of net0 | `vmbr0` |
| `VM_MAC`, `VM_VLAN`, `VM_MTU` | net0 options, or empty | generated MAC |
| `VM_WAN_BRG` | Bridge of a second network card, net1 | none |
| `VM_CLOUD_INIT` | `yes` or `no` | `no` |
| `VM_PASSWORD` | Root password for cloud-init | generated and shown |
| `VM_START` | `yes` or `no` | `yes` |
| `VM_ONBOOT` | `yes` or `no`: start together with the host | `yes` |
| `VM_STORAGE` | Storage for the disks | asked if there is a choice |

## 6. Extension points

### 6.1 LXC

Three seams exist for extending the LXC install path. Each answers "if I
need to add something that doesn't fit, where do I look?"

**Adding a lifecycle stage.** When the install path needs a new phase
that doesn't fit into existing stages — for example, host-side
configuration after the container is created but before `complete_install`
runs. The seam is the shim: a new framework function call goes into
`bootstrap/lxc` and the function itself is added to `build.func`. The new
function must follow the same pattern as existing stage functions (it
receives global state and may invoke user hooks).

**Adding a user hook.** When a maintainer wants script authors to be
able to define custom behavior at a specific lifecycle point. The hook
is invoked by the framework function that owns the stage where the hook
fires — never by the shim directly. The framework function's
documentation and `function-reference.md` list available hooks and where
they fire. Adding a new hook means adding an invocation inside the
owning framework function and documenting it in `function-reference.md`.

**Modifying the in-container experience.** When every install needs to
include a new step inside the container — for example, a new setup
routine that runs before `install_script` or a new cleanup task after.
The seam is the pipeline argument passed to `build_bundle install ...`
in `build_container()`. Adding a step to that argument list applies it to
all LXC installs. The underlying bundle assembler (`misc/bundle.func`)
handles inlining and transport — no changes needed there.

For a catalog of existing framework helpers and their file locations,
see `function-reference.md`.

### 6.2 Addon

**Adding a user hook.** Add the invocation inside the owning framework
function in `misc/addon_lxc.func` (`addon_run_install` for install-path hooks,
`_addon_bundle_write` for bundle-embedded hooks) and document it in
`function-reference.md`. The shim never calls hooks directly.

**Modifying lifecycle behavior for all addons** (e.g. a new guard, a
pre-install check). The seam is `addon_dispatch` / `addon_run_install` in
`addon_lxc.func`.

**Modifying bundle composition** (new baked variables, extra inlined files,
different self-destruct behavior). The seam is `_bundle_contents` in
`bundle.func`, with a closed lxc/addon profile. `_addon_bundle_write` owns only
local staging/publication; `build_bundle` owns pct delivery. Framework file
membership, ordering, fetching and inlining belong only to `bundle.func`'s
`_framework_library_inventory`, `_framework_library_fetch` and
`_framework_library_contents`; adapters do not carry separate file lists.


### 6.3 PVE

**TBD**

### 6.4 VM

**Adding a setting.** Give it a default and a check in `vm_check_settings`, use it
in `vm_create`, and add it to section 5.4.

**Adding a step.** Add a function to `misc/vm.func` and call it from
`_vm_lifecycle`. It must return nonzero on failure, because errexit is off there.

## 7. Shared runtime and release maintenance

Runtime and provider changes stay in the existing `tools.func` public helpers.
`setup_nodejs` establishes its safe `/opt` cwd before legacy cleanup or any npm
work, and refreshes the NodeSource signing key before same-major apt metadata/
upgrade work. Key refresh remains a reported noncritical failure; configured
Node/module versions and existing npm/pnpm pins are not globally changed.
`download_gpg_key` downloads privately, processes and validates with GPG in an
owned same-filesystem stage, then atomically publishes. All modes preserve the
last-known-good key on transfer, processing, validation or publication failure.
Existing key mode/owner are retained; fresh keyrings use0644 for apt readability.

Large release/source/archive and runtime download/build stages share
`_tools_stage_dir` in `tools.func`, including `github.func`'s private checkout.
A nonempty receiving TMPDIR is authoritative, even when explicitly RAM-backed.
Without it, an existing writable /var/tmp or /opt must positively resolve to a
non-tmpfs/non-ramfs filesystem; unavailable disk staging fails, without a /tmp
fallback. Metadata-sized response files and same-filesystem atomic publication
stages keep their separate existing owners. Ruby passes its owned stage to
ruby-build's build/cache and temporary roots and reports retained failed-build
evidence rather than deleting it. No shared-stage sweeping is introduced.

`run_downloaded_script URL INTERPRETER [SCRIPT_ARG...]` owns one completed external
installer transfer in a private `_tools_stage_dir` directory. It checks native
`curl -fsSL -o` status without retry or status remapping, then requires a nonempty,
nonsymlink regular file before calling the interpreter with filename and literal
arguments. The interpreter may be a hook-local adapter function. Stdin, cwd and
inherited environment remain caller-owned; `$STD` wraps the whole operation when
quiet logging is wanted, never the source producer. Invalid downloaded content
returns65. Cleanup removes only the owned file and its empty directory; unexpected
installer content is retained and reported. Transfer/interpreter failure wins over
cleanup failure, and cleanup-only failure is nonzero. The helper adds no global
trap and does not replace the install-failure or update-pending owners.

The installer AST policy rejects visible curl/wget streams into literal bash/sh
and downloader command substitutions in their actual `-c` operands inside
maintained LXC/addon hooks.
It resolves common literal options and the unquoted `$STD` wrapper; `$0`/positional
data, ordinary literal commands and checked files are not downloaded source.
Nested quoted shell text, emitted heredocs and arbitrary dataflow remain outside
this bounded policy. Original-hook and emitted-command consumers cover those
boundaries separately.

Homebrew's hook-local adapter opens the completed private file in the enclosing
hook and feeds its stdin to the selected `su -` login user with `NONINTERACTIVE=1`.
The user needs no traversal access to the stage. Jellyseerr's opt-in migration
emits a standalone Bash updater through a checked sibling stage, mode0755 and
atomic rename. It carries the exact current transport/staging function definitions
and a local stderr error printer, without a network framework load or inherited
function requirement. Publication failure preserves the previous command; migration
downloads and runs only on the next invocation. Native login and fresh-process
consumer gates remain distinct from AST acceptance.

`setup_nodejs` retains its npm pin and unversioned pnpm major default, but explicit
module versions are never rewritten to that default. Corepack hash suffixes stay
separate from the npm version operand. Global package metadata supplies every
declared executable name, including scoped/string-bin packages; missing commands
trigger reinstall of the same selected package, never an unrequested latest
fallback. Failed installation or a still-missing consumer returns failure. A
cached Node major cannot bypass missing-npm recovery through its package owner.
PHP-FPM queries the intended unit's LoadState directly: only positive loaded or
not-found states admit service control or absence, and failed queries propagate.
Fresh rustup setup checks a complete download before execution, retries that same
download/install boundary three times with the selected toolchain/profile, and
retains the exact terminal status and failed stage. Optional uv completions bypass
the quiet wrapper, generate into a private sibling, and publish nonempty stdout
only after success; failure preserves a prior working completion.

Database credentials and compatibility remain in the existing core/tools owners.
`install_packages_with_retry` certifies the entire required operand set, never a
partial individual fallback. A successful batch retains its fast path; exhausted
required-set retries return the final APT status before consumers publish success.
Core's returning `generate_password(length)` completes and checks each entropy
producer before filtering, publishes only the complete alphanumeric result, and
retains exact producer failure status. MariaDB, MySQL, PostgreSQL and generated
password prompts share it without replacing explicit passwords. DB credential
files retain private creation; explicit paths do not require an app global, and
default paths derive from APP with the legacy APPLICATION fallback.

Debian 13 MySQL uses actual trixie component/architecture metadata through the
existing repository writer. Its fresh 8.4 default is unchanged; installed MySQL
versions are not purged, upgraded to another major or replaced by MariaDB after
failure. Unsupported installed lines fail before repository/package effects.
PostgreSQL uses the repository's canonical apt.postgresql.org key URL.

ClickHouse admission stages the exact official common-static package through its
signed Release/index/package hash chain and runs that build's early instruction
checks before database/package/service effects. The same payload is installed
with matching pinned server/client packages. No blanket AVX2 requirement is
applied to historical x86 builds or ARM. A version command is package/CPU admission,
not a functional database proof.

Meilisearch treats selected full versions, including patch releases, as distinct
database formats. Its installed update owner establishes native TOML capability
(tomllib, installed tomli/toml, or the distribution's python3-toml) before service
or data effects. Missing parser capability is distinct from malformed operator
configuration. It reads that TOML, checks the known
config-only service command and refuses unresolved storage/environment overrides
instead of guessing a data path. A checked stop precedes copying the original;
the old binary exports from that private copy on a child-owned loopback endpoint.
The exact selected binary imports into a sibling candidate. Index/document counts
precede public activation; final health/version consumption precedes release-marker
publication. Before attempting public activation, failed export, import or
publication returns nonzero and restores the original data/binary when possible,
retaining recovery paths if restoration itself fails. Once activation is attempted,
even a failed start may have acknowledged writes: subsequent failures retain the
candidate at its live data/binary paths, the prior release marker and original
recovery evidence, with a nonzero pending outcome and no automatic rollback.
Public counts may legitimately change after the private migration proof. Successful
migration also retains the prior data/binary. No failed-dump fallback clears live
data, and the owner does not infer migration completion from health alone.

`_uv_required_spec(dir)` owns the configuration read for both exact and range
consumers: root `uv.toml` first (even when it masks a pyproject requirement), else
`[tool.uv]` in `pyproject.toml`. Quotes, sections, comments and the legacy bare
exact value remain supported. Status1 means no requirement,65 a malformed one.
`_uv_required_version(dir)` remains the exact-pin compatibility wrapper; a range
still returns1 through that interface. `setup_uv` selects explicit UV_VERSION,
then the project requirement, then latest only when no requirement exists.

Ranges support comma-separated AND clauses `==`, `!=`, `<`, `<=`, `>`, `>=`, `~=`
with numeric bounds. Compatible-release upper bounds follow the supplied precision
(`~=0.12.15` is below0.13; `~=0.12` is below1). The release-list request is completed
and JSON-checked across all release-list pages, filters draft/prerelease/nonstable
tags and version-sorts the complete result. Unsupported syntax, a failed page and
no satisfying stable release fail rather than installing incompatible latest. Exact
pins and explicit overrides do not require range enumeration.

GitHub version lookup, checking and deployment share a small request/selection
boundary, not a cross-forge coordinator. Completed curl status and JSON shape are
checked before selection. HTTP status is a named output so token recovery stays
in the caller for subsequent asset downloads; diagnostics never enter JSON output.
Latest requests honor the designated stable `/latest` object when it satisfies
the optional literal tag prefix; otherwise they enumerate the complete checked
release list. Prefix means raw `startswith`,
not numeric/component matching: include the actual leading `v` and the desired
separator (`v1.2.` excludes `v1.20.0`, whereas `v1.2` matches both). Pins retain priority and raw tags
are preserved; one numeric-v compatibility helper handles comparisons and markers
without stripping the leading character from word tags or adopting mangled markers. A requested
release never falls back to another release's asset; latest asset fallback stays
within the selected prefix. Existing own-marker, force and checked-copy behavior
is retained.
One private list owner handles complete pagination for uv and prefix selection.
It checks every page, refuses repeated-page/nonprogress responses and
publishes a list only after completion. A prefix cannot infer published/stable
release state from Git tags if that release list is unavailable.
Unfiltered latest lookup retains semver Git-tag fallback when no stable release
exists, including a successful empty/prerelease-only list. Malformed/incomplete
producers are errors. Older-asset lookup separately retains one checked request
bounded to the original15 releases, returning the first compatible match in API
order; it never paginates into ancient history. Request diagnostics stay on stderr
and provide safe authentication/rate-limit hints. The public checker ends its
owned spinner on failure, including failures before an HTTP request.

GitLab latest-version lookup, release checking and deployment use
`_gl_release_json`, with completed HTTP/JSON validation in
`_gitlab_release_request`. Private metadata
files belong to each invocation and failed selections clear their caller output.
The named HTTP output remains distinct from curl status: even HTTP200 cannot
certify a failed partial transfer. Metadata private-token authentication is limited
to the GitLab API origin and is not forwarded through redirects. Invalid release
objects/lists and HTTP errors return22; curl failures retain their status, except
status1 is reserved for the public checker's no-update result and maps to22.
No matching release returns250. JSON validation checks nonempty string tags and
typed asset-link containers/consumed URLs before any selection.

`check_for_gl_release(app, repo, pin, reason, prefix)` consumes its optional fifth
literal raw-tag prefix. Latest walks checked100-release pages in GitLab's
`released_at desc` order until the first matching tag or genuine exhaustion;
repeated page content fails. It does not version-sort or invent prerelease
filtering. Pins ignore the latest prefix, require their returned identity, and
permit only a numeric-v spelling alternate after404, never a latest-release
fallback. Raw selected tags stay distinct from normalized numeric-v marker values.
The checker clears stale `CHECK_UPDATE_RELEASE`, checks own legacy-marker writes
and retains force and pin-reason behavior. The latest-version adapter retains its
existing `(repo, strip_v)` signature and numeric-v normalization default.

`fetch_and_deploy_gl_release(app, repo, mode, version, target, asset, prefix)`
retains the original effective request separately from its selected raw tag and
normalized marker. Archive URLs encode that raw tag, including slash/word tags;
source/archive replacement and single-file publication keep their existing checked
owners. A final marker-write failure returns252, never deployment success. Tag mode
still requires an explicit effective pin and uses the repository archive API,
without a release-object fallback.

Only genuine asset absence250 on an original latest request may enter GitLab's
bounded15-release older scan. Every candidate must match the same literal prefix
and differ from the selected raw tag. Its one completed response is checked by
the shared request owner; malformed metadata, transport and selection errors
propagate rather than becoming absence. Binary candidates use the shared Debian
selector and checked architecture unchanged. Prebuild/singlefile share the
ordinary-scope `_gl_asset_urls` and `_gl_asset_select`: complete typed URL records,
no control bytes or word splitting, and the same whole-basename glob before and
after fallback. Their existing first matching asset and terminal/nonterminal
fallback consent behavior remain. Explicit and main-app ambient pins never scan
or prompt for another release's asset.

`check_for_gh_release(app, repo, pin, reason, prefix)` adds only the optional fifth
argument. `fetch_and_deploy_gh_release(app, repo, mode, version, target, asset,
prefix, selected_json_file)` adds optional seventh/eighth arguments. Its eighth
argument is a caller-owned output file: cleared at call start and written with
the actually selected release object on success, including no-op success and
older-asset fallback. Internal response files/stages are private and removed by
their owners. No global temporary metadata file or exported last-response state
is used.

LXC and addon release-check callers preserve the checker's three outcomes:0 selects a raw
`CHECK_UPDATE_RELEASE` for deployment,1 alone is a successful no-update result,
and all other statuses return unchanged before app effects. The update runner
cannot retain pending for a checker error swallowed by a successful hook.
`tools/ast` checks literal `check_for_gh_release`, `check_for_codeberg_release`,
`check_for_gl_release` and `check_for_gh_tag` calls in maintained LXC/addon update
hooks against the
established positive `if` with an immediate status capture (`status=$?`, with or without `local`) in `else`,
followed by `[[ "$status" == 1 ]] || return "$status"`. No-update messages or
cleanup may follow those two guards. Independent component checks keep their own
selection: corresponding deployments consume that check's raw tag, captured
locally when a later checker could replace it. The tag-only helper retains raw
comparison and latest-only literal prefix semantics; it is not a release selector.
Public checkers clear stale selection before producers and reserve1 for completed
no-update equality. Internal producer1 maps to22; other established error statuses
are preserved, including252 for failed marker reads/publication.
Unrecognized shapes are
reported as statically unproven, not runtime failures. This bounded contribution
check rejects child-shell, background, pipeline and nested-function contexts.
Its named root recognizer additionally admits an undecorated function-subshell or
one sole undecorated subshell in an undecorated function block. No recursive
wrapper unwrapping or script-name exemption is used. This is a syntactic terminal
carrier, not a proof of arbitrary EXIT traps, shell options or invocation contexts.
Kosmozoo's actual recovery trap/runner belongs to its cold fixture; a masking-trap
counterexample in release-check-errors records that static limit.
Checker prefixes admit only distinct scalar UPDATE_FORCE/var_appversion assignments
made of ordinary literal/quoted data and simple named parameter expansions.
Append, arrays, indices, evaluated substitutions and parameter operators remain
statically unproven. Invidious/Immich keep these inputs scoped to the checker.
The policy does not resolve dynamic command names, eval or indirect helper calls,
and does not prove deployed bytes or service activation. Tube Archivist's emitted
recipe is not an outer-hook literal CallExpr; maintenance-tubearchivist/native-unit
and its actual recipe consumer cover it. Cold-hook cases retain release-selection,
input-scope, pending-outcome and retry proofs; AST acceptance cannot replace them.
Copyparty's stock source uses that managed contract. A saved custom URL instead
remains operator-managed, with checked staged executable publication and no
GitHub version check or marker claim for the custom source. It invalidates any
old managed-version marker before custom publication, so a later return to the
stock source cannot use stale release metadata to skip deployment.

Copyparty and AdGuardHome-Sync failure recovery observes prior service activity
and positively verifies the previous runtime before restarting it. Copyparty
restores and verifies its executable/managed-marker pair after failed publication;
an unverified rollback retains its owned stage and stays stopped. AdGuard restores
configuration and compares its full installation's names, bytes, links, modes and
owners before recovery; a partial/unverified deployment stays stopped. Initially
stopped services are not started. The original update failure and pending state
survive recovery attempts, and both systemd/OpenRC paths have cold-hook coverage.

Generic GitHub API, tag and release requests share a completed HTTP owner.
`GITHUB_TOKEN` takes precedence over `var_github_token`, and either is used on
the first request. A rejected configured token or a response explicitly naming
organization SAML/IP restrictions can trigger one request-local anonymous retry;
credentials for other repositories remain unchanged. Response bodies and token
values never enter diagnostics. Public version parsers establish jq with
dependency output on stderr. Tag enumeration validates complete responses and
pages before selecting a tag, excluding numeric dev/alpha/beta/preview/pre/rc
spellings while preserving literal word/date tags and caller prefixes.

Tag/release checkers and deployers use one main-app pin selector. An explicit
requested version wins; only an exact normalized APP/NSAPP/APP_SLUG identity may
consume `var_appversion` for a latest request. Substring matching and unknown
script identity never propagate app pins into prerequisites. GitLab tag mode
requires a resolved explicit/main-app pin and publishes the source archive
through the existing checked replacement owner without requiring a release.
Numeric-v release compatibility is bidirectional; word tags remain literal.

Intel metadata consumers allocate their own file, pass it through the existing
optional-command subshell, call `_resolve_igc_tag(outvar, selected_json_file)` and
remove that file. Jellyfin uses the same explicit transport. This changes metadata
association, not package ordering, device eligibility, optional-failure or GPU
hardware policy. A later fetch for another repository cannot replace that call's
selected metadata.
Jellyfin's required update path refuses missing/unresolved compiler-pin metadata
with250 before requesting IGC, rather than letting an empty pin imply latest.
The optional Arc/modern paths retain their existing missing-pin skip behavior.

`get_system_arch(source, amd64_alias, arm64_alias)` retains its dpkg default and
existing normalized uname/both modes. Explicit second/third arguments map release
asset aliases, e.g. `get_system_arch both x64 aarch64`; no global architecture
rename or application default change is implied.

GitHub, Codeberg and GitLab binary `.deb` selection, including GitHub/GitLab's
bounded older-release scans, share `_release_deb_select`. Checked provider asset
containers yield a completed JSON URL array; malformed data or failed producers
are errors, not an empty inventory. URLs with control bytes refuse before line
iteration. Identical URLs are deduplicated, but distinct URLs remain distinct.
Selection uses the URL path basename without query/fragment, requires `.deb`, and
treats a supplied whole-basename Bash glob as a constraint that never relaxes.
Separator-bounded architecture labels normalize the supported Debian families
and release aliases; foreign or conflicting labels are inapplicable. Native,
architecture-independent and unlabelled candidates have equal standing. Exactly
one succeeds; absence returns250, ambiguity/invalid input returns65 (or the checked
producer's failure). No ordering chooses among multiple applicable packages.
Checked native `dpkg --print-architecture` supplies selection once per deploy/scan;
there is no uname or amd64 fallback for failed/unknown native architecture. Only
absence250 on a latest request can scan older releases with the same pattern and
architecture; ambiguity and errors terminate, and pins never scan. Selected older
metadata crosses the identical selector again. Codeberg has no older-release scan.

Before service inventory, pending records or package effects, `_deploy_release_deb`
uses `_release_deb_architecture_check` for those three release adapters. Native
`dpkg-deb -f PACKAGE Architecture` must be exactly the checked native Debian
architecture or `all`, regardless of a plausible or unlabelled filename. Invalid
or foreign package metadata refuses65; producer failures propagate. URL package
installation retains its existing behavior and does not gain this release check.

GitHub, Codeberg and GitLab binary `.deb` deployment share the internal APT
installation boundary. `FORCE_DEPLOY=1` requests `--reinstall`, so an installed
same-version package is unpacked/configured again instead of a successful APT
no-op. Unforced installation is unchanged. Each adapter retains its selected
package, conffile options, `$STD` handling, dpkg fallback and failure status;
failed required package work does not publish its release marker. The URL `.deb`
route also supports this opt-in force behavior, without a version marker or any
change to unforced URL installs. This contract does not change repository
dependency installation or other package backends.

`_deploy_release_deb` encloses the primary APT operation and existing dpkg
fallback with one package lifecycle boundary. For the offline GitHub, Codeberg
and GitLab routes, checked package/database metadata and direct system-unit
queries capture prior activity before installation. After successful package
work and daemon reload, previously active services restart; a fresh package's
enabled services start. Existing inactive services stay inactive, including
app-hook stops before migrations. Template units and user units are not started.
Required query/reload/control failures propagate without advancing the release
marker or retrying package work. The URL route keeps normal package-owned init
behavior without introducing SYSTEMD_OFFLINE or extra service control.
The package owner records outstanding fresh/restart actions as private, checked
data under `/var/lib/scripts-underground/release-services/<package>` before
package effects. Failed package, reload or control attempts retain the obligation
for the next invocation, even after installed/active state changes. Successful
completion removes it. Fresh actions still require positive enablement; existing
inactive services without an obligation stay inactive. Unsafe/malformed records
or units absent from the selected package refuse before package effects. This
extends pending-operation ownership, not a package rollback transaction.

All three singlefile adapters use `_deploy_single_file`: download privately,
decode gzip/bzip2/xz/zstd single-binary assets, then prepare the completed file
and mode in a private same-filesystem stage before rename. Tarballs and jars
are not mistaken for compressed single binaries; decoded jars retain0644.
Original-filename mode removes only a decoded compression suffix. Transfer,
decoder, copy, mode or publication failures leave the previous consumer intact
and do not advance its marker. URL bare-ELF deployment uses that same publisher,
with content identification and a validated optional destination basename;
filenames alone never make arbitrary URL content executable.

GitHub clone/pin flows in `github.func` complete a checked private checkout before
calling `_deploy_replace_contents`. Failed clone/checkout/publication does not
advance the ref marker, even through conditional callers. Clean branch updates
use the same staged checkout and existing keep-path contract, never git clean;
ordinary pull and tag/commit update semantics stay unchanged.

### Checked replacement and application persistence

`_deploy_replace_contents` is the shared source/archive replacement owner for
GitHub tags/releases, Codeberg tags/releases, GitLab releases and URL archives.
The URL route also extracts and checks before any live replacement. Existing
`CLEAN_INSTALL_KEEP` paths are protected against both cleanup and incoming source
defaults, in clean and merge modes. Its legacy space-separated string remains
unchanged. The optional indexed Bash array `CLEAN_INSTALL_KEEP_PATHS` adds literal
paths losslessly, including whitespace, alongside that string. Both require
normalized relative paths; absolute/root/dot/dot-dot/empty components, trailing
slashes and wildcard paths fail65 before effects. Legacy string control separators
also fail65; array elements are never word-split. Missing paths can receive source
defaults. Symlink ancestors protect the link itself.
`CLEAN_INSTALL_KEEP_UNKNOWN=1` additionally keeps every top-level entry the release
does not ship, so a clean replacement only removes files inside folders it owns.

A private source-only projection uses archive hardlinks when supported, independent
directories and checked full-copy fallback after removing owned partial links.
Existing merge directories and dot-merge branches stay in place: only incoming
replaced leaves and genuinely new directories are published in bounded argv
batches with associative membership. Old-only live contents are never projected,
copied, moved or traversed. Clean removal descends only persistent/mount ancestor
spines. Kept paths, links and
mounts never move, copy out/back or receive archive default bytes/metadata. Linux
mountinfo identifies nested/same-device bind mounts without walking their data.
Incompatible merge directory/file/link types fail252 before live replacement;
ordinary payload data never follows a destination symlink into user data.
The existing same-filesystem aside contains only replaceable siblings; failed
publication removes attempted planned leaves and only empty planned directories,
retains unrelated concurrent entries, and restores prior entries around them.
Restore batches require absent destination names, never overwrite/nest around a
conflicting writer, and verify no-clobber moves actually moved each old entry.
`_deploy_remove_owned_trees` guards the complete removal batch with the checked
`_backup_mount_inventory` reader/parser. `_deploy_removal_mount_path` resolves
physical comparison paths through native directory walks, including alias
ancestors and dot/dot-dot, while preserving every original `rm -rf --` operand
and its order. A terminal symlink without a trailing slash remains a leaf;
directory operands with a trailing slash are resolved as directories. Pathname
whitespace, backslashes and trailing newlines remain literal. Empty/root paths,
unresolved parents and unavailable/malformed inventories refuse252. An exact or
nested mount in any operand retains the whole batch, including stages/asides.
Every physical mapping is rechecked before removal; a changed mapping refuses.
These are checked observations, not atomic protection against an external
mount/rename after the final observation. Backup's stricter lexical-parent
admission remains separate and unchanged.
There is no new-sibling sweep. An incomplete restore is an error
with its recovery location retained. Source inputs and target-root mode/owner
are unchanged. This extends the checked helper, not a transaction/journal engine.

CLIProxyAPI declares config.yaml/plugins/data, Sure storage, PrivateBin cfg/data,
and ByteStash current data. PrivateBin update leaves existing config/data metadata
alone and initializes ownership only when the data path was absent. Critical
CLIProxyAPI/PrivateBin config must exist rather than being silently reset. Legacy
ByteStash `/opt/data` lies outside the replacement root and is untouched; update
does not restore unrelated/stale backup data over it. Fresh ByteStash2CPU/2048MiB
defaults match pinned upstream and catalogue metadata; existing resource/settings
overrides and installed service units are not rewritten.

HomeBox, Hoodik, Gotify and Gogs updates use `_gh_deploy_archive_binary` with the
checker's raw selected release and their exact
`homebox`/`hoodik`/`gotify-linux-ARCH`/`gogs` executable member. Gotify reuses one
checked architecture for its ZIP asset, member and destination; its UI is embedded
in the executable. Gogs uses one checked architecture for its tar.gz asset; its
default config, public assets and templates are embedded. Custom configuration,
custom assets and operator-supplied disk public/templates stay untouched. The provider
owns staging/extraction; this existing publisher owns the executable and marker,
retaining the previous pair on handled publication failure. Every other path stays
in place, including unknown/custom state, hidden config/data, links and conflicting
archive defaults. Hoodik's external `/opt/hoodik_data` is also untouched. No app
configuration parser or keep-path inventory is needed for this executable-only
update. Fresh install/config creation and service inputs remain unchanged. Cold
fixtures exercise archive publication and controlled file readers, not the native
applications' configuration/startup contracts; those still need guest qualification.
Gotify's v2 YAML and v3 environment configuration remain byte-identical; this does
not establish cross-major compatibility or perform a configuration migration.

Kavita and Cleanuparr releases have many files, so their updates copy the release
over the install without `CLEAN_INSTALL` and keep `config` whole. Nothing the
release does not ship is removed: libraries or custom data paths inside the install
survive, and files dropped by a newer release stay behind unused. Their cold cases
share `tests/lib/runtime-hooks/kept-state.sh`.

HedgeDoc, Pingvin Share and Storyteller share their dependency, build and unit steps
between the install and update hooks through a `var_lxc_<app>_recipe` value, because
bundles carry only the hooks and `var_lxc_*` context. HedgeDoc uses upstream's release
archive with the prebuilt frontend and is extracted over the install, as upstream
documents. Pingvin Share builds its backend and frontend packages and serves both
through Caddy on port 80. Storyteller follows upstream's Dockerfile for the
`applications/web` layout. Updates repair only the exact broken settings and units
written by earlier versions of these scripts; anything an operator changed is kept.

Kanboard updates its Git checkout with `git merge --ff-only --no-overwrite-ignore`
on the revision it just fetched and compared. Git refuses the update when it would
replace an untracked or ignored file, or when local commits diverge.

Scrutiny's fresh hook resolves the main application request before fetching its
web executable into a private disk stage. The provider's completed metadata
selects the exact raw tag for the frontend archive; that archive's normalized
contents live under `web/`. Only a complete executable/index pair plus the relative
consumer link reaches `/opt/scrutiny` through the shared merge publisher. Live
configuration/data never enter the projection or a copy-out/copy-back operation;
inherited literal keeps and mount/link protections remain with the shared owner.
The private provider's nonempty main marker publishes afterward through a checked
same-directory file and rename. A later marker failure remains an install failure,
not runtime rollback. Guarded cleanup removes only this hook's owned disk stage,
reports a retained path and preserves the original failure over cleanup failure.

Fresh Scrutiny provisions InfluxDB2 through the existing Debian repository helper,
requires installed version2.8.0 or newer and writes native YAML with the SQLite and
frontend paths, port80 and local InfluxDB inputs. Independent checked OpenSSL
entropy supplies a private password/token in a same-directory mode0600 publication.
An existing regular YAML is preserved byte-for-byte with its mode on fresh retry;
a nonregular target refuses. Scrutiny itself owns native InfluxDB onboarding, not
the installer. Checked daemon reload, InfluxDB enable/start and Scrutiny enable/start
follow runtime/config publication. Cold fixtures use actual release/extraction/
publication owners and a controlled configuration/frontend reader; service status
does not prove native onboarding, HTTP, collector data or rendered dashboard state.
Updates stage the matched executable/frontend pair before stopping the service and
restart a previously running service after a failure only on its verified old files.
An install with our own unit, no drop-in and either no configuration or the exact old
stock one gets the fresh InfluxDB/configuration setup; exact old stock units are
replaced. Every other configuration, including external database/token settings, is
kept. These update paths have not yet run natively.

The separately invoked `scripts/pve/scrutiny-collector.sh` owns its standalone
PVE lifecycle, without extending the PVE bootstrap into an installer framework.
It admits root/PVE before effects, completes all three framework transfers before
sourcing them, and acquires `app_maintenance_begin scrutiny-collector` before
managed state. Its exact owner token and completion marker distinguish an
interrupted installation from unrelated occupied executable/unit paths. It owns
only the collector executable, service, timer and private state, not the dashboard
or all of `/opt/scrutiny`. Release selection and singlefile publication stay in
tools.func, with the same component identity and private marker HOME on install
and update. Updates preserve unit bytes and activation state.

Native collector.yaml (then collector.yml) is the configuration owner; initial
endpoint/host inputs are JSON-escaped into valid YAML only when neither exists.
The service uses native default config discovery and a standard system PATH,
not an extra config layer or EnvironmentFile. A checked first oneshot and daily
02:00 persistent timer activation precede the installed marker. Per-device
upstream failures can still return process success, so this result certifies
process/timer setup only. Device registration and fresh metrics in the actual
dashboard API/UI remain separate native gates. The fixture runs the production
lifecycle and shared release publisher with controlled command/config consumers;
it does not certify native Viper parsing, physical SMART access or HTTP delivery.
Uninstall checks timer/service stop and active-state queries before removing only
owned files, retaining config, surrounding dashboard data and shared packages.

### Bounded application source/startup compatibility

OneDev install/update uses the current ~sites/public distribution URL. The extracted
root release.properties version must match the selected/requested release before
upgrade, and installed metadata must still agree before own-marker publication.
The mutable latest archive is never silently relabeled as GitHub's selected tag.
Both installed legacy onedev and
current onedev.server units are supported; after an app-owned upgrade, service
selection reflects the unit that remains. Failed downloads/upgrades do not start
the service or advance the own marker.

Apprise copies the static directory's contents into the documented /s document
root on install and update, including when that root already exists. Its bounded
HTTP fixture proof verifies actual upstream CSS bytes and changed revision bytes
at the consumer URL; it is not a full Apprise/Nginx/Django installation proof.

Pelican supplies explicit noninteractive environment setup URLs. Update preserves
the existing .env/uploads/plugins/SQLite paths through checked replacement, then
uses the application's Dotenv dependency to decode the existing APP_URL. SQLite
journal/WAL/SHM siblings, including whitespace-named files, are added losslessly to
the local inherited keep-path array and retained through failure and pending retry.
Matching
outer quotes are parsed without deleting embedded apostrophes; missing/invalid
settings are checked errors, never guessed defaults. Composer/Artisan migrations
remain application-owned. Wiki.js follows wiki-v2 and preserves config/data, with
SQLite database/sidecar preservation and rebuild conditional on an existing SQLite installation; the
fresh PostgreSQL default and existing runtime/database-major choices stay intact.

Sonarr's default checker/deployer select the v4 stable line and use the existing
architecture alias API for x64/arm64 assets. Explicit provider pins retain their
priority. Gluetun follows the canonical passteque repository in metadata/check/
deploy and asks the existing Go helper to read the selected source requirement;
explicit local Go versions override that optional project input. Project go and
toolchain directives are minimums: a satisfying installed stable version stays;
otherwise checked official release metadata selects the latest stable patch of
the required minor, including historical initial tags without .0. Failed metadata
or download leaves the previous runtime in place; other callers keep their
existing latest/explicit-version selection.

### Application-owned runtime/build inputs

App hooks consume metadata from the selected deployed source rather than a
different branch's text or an unrelated latest release. Their installed database
major, credentials, data paths and existing service options remain caller-owned.
Required build/migration errors retain the update-pending flag for a normal retry.

| Application | Selected-source contract |
|---|---|
| Radicale | Native TOML optional dependencies determine supported bcrypt/argon2 extras in both installation and deployed unit command. Native INI/unit parsing identifies configured in-tree credential/calendar paths before replacement. |
| Discourse | The saved environment, production Rails context and rbenv PATH apply to pnpm, database and asset commands. The Ruby version is derived from the deployed Gemfile `ruby` requirement on install and after the update's source pull (`~> X.Y.Z` selects the newest stable X.Y patch from the ruby-lang.org release index), not a script constant. The libvips version the source's worker requires (Debian 13 ships 8.16) is checked and, when missing or older, the pinned, checksum-verified upstream 8.18.7 release is built into `/usr/local`; a newer requirement than the pin stops with 65. Both application and Sidekiq stop/start together. Nginx changes are validated and reverted on validation failure; updates do not provision a new PostgreSQL major. |
| ThingsBoard | Its Java25 source requirement applies to fresh/update paths. Package upgrade preserves existing configuration and database provisioning; the downloaded package is an owned temporary artifact. |
| AliasVault | The supported core `--web` target and React `apps/web` build replace the retired Blazor layout. Node24 consumes the current dependency graph; `apps/web/dist` publishes into the existing served `client/wwwroot`. Existing settings, certificates, secrets and data are protected before source/build work. |
| Tracearr | The selected packageManager and production server dependency closure include shared, emails and the runtime logo. A private runtime projection publishes through the checked helper; existing data, environment and prestart/database-major context remain in place. |
| Twenty | The registered application-owned `command:prod upgrade` runs with the existing environment. Upload storage and lossless inherited keep paths survive replacement and failures; the script does not invent an alternate migration sequence. |
| Kima-Hub | Both analyzers use an isolated Python3.11 environment and the source's compatible NumPy/ONNX/Essentia pins, without system pip or TensorFlow. Public model inputs/exports and the offline tokenizer cache retain upstream checksum gates; native MusiCNN/CLAP parity gates precede service startup. Existing user models and unit options remain intact. |
| Paperclip | The selected pnpm version first performs a frozen install. Only a completed status1 with exclusively exact structured `ERR_PNPM_OUTDATED_LOCKFILE` errors permits one unlocked retry. Native Node dotenv parsing protects custom home/config paths and supplies the saved migration environment; network/auth/build/malformed/mixed errors remain failures. |
| Paperless-ngx | Default v2.20.15 remains pinned. A read-only native Dotenv/JSON/source-version preflight runs before hook maintenance or service/source/config changes. Explicit v3 overrides convert only proven exact glob semantics; unrepresentable directory globs, absolute-root collisions and malformed/ambiguous provenance return65 with actionable diagnostics. |
| Tube Archivist | Install/update share a definition-only, checked installed recipe transported in public LXC bundle context. Live source requires the publisher and, after admission, publishes the frozen retry command before mutating the app. Native EnvironmentFile reads supply persistent paths; mount roots and inode checks in the updater's namespace identify in-tree backing paths for literal keeps. Retained paths must not overlap generated runtime paths. The recipe rebuilds a recognized `.venv` with `uv venv --clear` only after checking its path and mounts. Updates admit only stock/generated units and check the effective Nginx includes and port before retiring the owned site; the moved site link records reload work across interruptions. Activation requires web health, a healthy provider listener owned by the managed service, a worker reply and real beat initialization. The persisted provider URL is initialized only when empty and verified with a new AppConfig read. |

Paperless format provenance is an app-owned comment in the existing config, not
separate transaction state. A glob-v2 comment records unchanged current values
before source replacement; regex values and regex-v3 provenance publish atomically
after the selected source is installed. Concurrent config edits are retained and
reported. Existing explicit regex intent stays byte-identical. The restart repair
reads base units and drop-ins, adds only missing defaults and preserves independent
user `Restart`/`RestartSec` directives, including same-version repair.

Podman Home Assistant's default update groups the initially running workloads by
their native `PODMAN_SYSTEMD_UNIT` owner. Pod members resolve through the current
infra container; infra objects are ownership inputs, never image-update targets.
Complete selection admission precedes group effects. Failed or malformed initial
inspection, unresolved non-pod ownership, a pod without a completed owner
observation, or contradictory pod-owner observations prevent all image/service
work and preserve existing intent bytes. A pod-owner lookup failure can block
only its exact owner when a consistent completed observation of that same pod
establishes the owner; every member and retained row for that owner is blocked.
Different pod IDs alone never prove independent owners. These pod associations
are invocation-local and do not enter continuation data.
The hook pulls every selected reference for an owner before restarting it once,
then joins distinct previously active member services with blocking `start`.
Stable workload names, exact image/reference/ownership readback and active units
establish completion; a successful restart retaining old objects is a failure.
Independent owners continue and the first failed status remains the batch result.

Under the existing framework maintenance lock, that hook owns schema1 continuation
data at `/var/lib/scripts-underground/podman-homeassistant-update.json`. Its private,
root-owned JSON stores only selected names, references and owner/member units.
Checked same-directory publication precedes pulls; successful group readback
retires only that group's intent. A failed recreation can remove every selected
container: the next ordinary frozen update still resumes those recorded units,
including inactive members, without selecting initially stopped unrelated work.
Unsafe, malformed or conflicting records fail instead of being replaced. Intent
retirement failure also retains the framework pending outcome. The public updater
still accepts only no arguments or `--clean`; the hook's optional first-argument
selection remains internal. Existing frozen commands need their normal refresh
before receiving this hook, with no new automatic refresh or service policy.

The runtime-hook suite discovers sorted regular `tests/runtime-hooks/*.sh` members,
each in a separate process. App models, setup and assertions live in that app's
file, including standalone fixtures. `tests/lib/runtime-hooks/harness.sh` owns only
app-independent cold-child isolation, status checks and pending retries; callbacks
and declared variants/path mappings supply app differences. Adding an app does not
edit a shared app switch or registry. The aggregator requires a zero exit and one
terminal `RUNTIME_HOOKS_RESULT failures=0` per member, and refuses empty discovery.
Discovery remains inside the existing context-bound suite/source tree and retains
its declared `MAINTENANCE_REFERENCES` input and public runner contract.
Harness members declare `script_type=lxc|addon`; install, update and uninstall
execute cold commands emitted by the shared bundle producer with the actual
profile inventory. Fixture state/path mappings and external-effect models do not
replace the framework's release, pending, lock or retirement owners. Addon cases
use source-declared settings and stable owner-bound identity, preserve the frozen
updater across retry and assert success-only command/alias/marker removal. The
generated install-hook pipeline is not a full source-bootstrap/publication proof;
the existing repository-backed producer-chain fixtures retain that responsibility.

The focused cold-hook tests execute actual helpers/files and native parser/module
consumers with explicitly modeled compilers, model weights, database provisioning
and service control. A bounded Node24/Vite compiler fixture verifies generated
HTML/JavaScript and all lock-listed Node engine constraints; it does not stand in
for a complete AliasVault Rust/.NET/React installation. Wheel import evidence
likewise does not prove neural inference or full Kima operation.

### Privacy, backups and pinned CPU build callers

`create_backup` certifies exact, newline-manifest coverage. Exact source mount
operands are skipped; parents containing nested mounts refuse before whole-parent
copy/certification, including ancestor extension. `restore_backup` restores
unmounted coverage exactly, including empty directories, metadata and link topology.
For live mounts it copies a private pruned projection, restoring ordinary siblings
around retained mount ancestors without touching mounted bytes, metadata or attachment.
Excluded coverage returns252 and retains the entire certified store and manifest for
a fresh-process retry; it never prints completion or retires partial coverage.
Producer failures retain their native status. Lexical/symlink admission and checked
mount inventories guard backup copying, composition, inspection, publication and
retirement. Restore passes its captured mount map into the removal/copy/move owners;
each affected operand's enclosing mount identity is compared again at mutation,
alongside the at/below-tree guard. These are fresh point-in-time observations, not
atomic exclusion of an arbitrary concurrent mount writer or application-level
transactional rollback.

Webtrees stages a Caddyfile candidate, preserving existing custom configuration,
then uses native `caddy validate` and the adapted route graph before publication
or reload. The private-path403 guard must precede serving/rewrite handlers. A
failed validation or unproven custom routing retains original bytes; a concurrent
edit is reported instead of overwritten. Privacy repair runs even when the app
release is unchanged. Its data directory stays live through checked replacement.

Zigbee2MQTT streams tar stdout directly into zstd; only the compressor is wrapped
by STD. Each archive has an exclusively allocated filename, including repeated
same-version operations. The completed pipefail status is captured before removing
the owned partial archive, and failure never advances to deployment. Existing
settings/coordinator data stay in place through source replacement and failures.

Immich's default release is app-local `var_lxc_release` (v3.3.1); an explicit
requested release retains priority. Fresh/update build the same selected source.
That source's Dockerfile selects the base-images tag and CPU interpreter, and its
packageManager/mise metadata selects build tools. The six pinned base-image library
recipes run from a private source stage, with revision records published after
success. Update's hook contains its own library compiler definition; unrelated
script-global functions are not assumed to cross the bundle boundary. An Immich
pin is explicitly masked for independent VectorChord selection.

Updated app artifacts are privately built and published through checked replacement.
The app build stage is allocated beside the persistent live application under
`/opt/immich`, independently of a potentially RAM-backed production TMPDIR.
The app publication call also scopes TMPDIR to that install disk, so the shared
helper's projection can hardlink the large input instead of falling back to a
cross-filesystem copy into global scratch. The caller owns exactly its allocated
app stage: a cold-contained checked build/publication function returns every
required failure, then the caller leaves the stage and attempts its checked
cleanup on both success and failure. The original build/publication status wins
if cleanup also fails; successful work cannot hide a cleanup failure. Unknown
prior app stages are never swept or reused.
ML dependency synchronization still operates in the existing installed venv. The
app-artifact publication proof does not establish ML-environment atomic rollback;
failed ML operations remain fatal and retryable through the pending-update owner.
Native environment parsing protects configured data in either the source or app
root, plus the existing upload link/runtime and inherited literal keeps. Existing
environment/database-major choices remain intact. Geodata repair targets the actual
geodata directory and uses an exact symlink destination, including same-version
repair. Optional source-pattern rewrites distinguish grep's no-match1 from genuine
producer errors and pass filenames losslessly. Python/ML/plugin-tool retries have
explicit exact-status exhaustion boundaries; Frigate's wheel caller does likewise.
No successful build message or later stage follows exhausted retries.

The focused proofs distinguish native Caddy HTTP, tar/zstd streams, filesystem
preservation and selected-source geodata readers from modeled application/image
library compilers, database/service operations and ML environments. These outcomes
do not establish full Immich operation or postponed GPU/model functionality.

Forgejo fresh HTTP defaults use port80 without running the application as root.
The Debian installer follows the documented login-capable `git` account with a
fresh `/home/git` home, reuses an existing account/home, keeps executable code
root-owned and grants only the service's bind capability. Existing service/home/
SSH/config/data/port settings are not regenerated by the updater.
The new Debian unit does not impose NoNewPrivileges, which would also restrict
legitimate setgid helpers. Native onboarding/SSH proof does not establish mail
delivery behavior. Alpine retains
the distribution's `forgejo` account, home and OpenRC contract. A new package
configuration gets port80; an existing configuration is retained. File capabilities
already configured before package replacement are restored afterward, rather than
granting new capabilities to an existing high-port/no-cap installation.

Native Forgejo acceptance is a distinct owned-CT gate: actual web onboarding on
port80, repository SSH clone/push and an independent consuming clone, followed by
real update preservation with custom account home, SSH keys, repository/data paths
and port. Source/callback fixtures, version output and service startup are not
substitutes. Native template/package/rootfs/temporary-peak accounting must admit
each variant before creation/download; a blocked variant stays explicitly unverified.

## 8. References

- `misc/bootstrap/lxc` — LXC entry-point shim
- `misc/bootstrap/addon_lxc` — Addon entry-point shim
- `misc/bootstrap/pve` — PVE entry-point shim
- `misc/bootstrap/vm` — VM entry-point shim
- `misc/bundle.func` — Self-contained bundle assembler (`build_bundle`, `_framework_cache_ensure`)
- `misc/ssh-access.func` - Shared key selection and opt-in app-account SSH access
- `misc/build.func` — LXC framework (orchestration, container creation)
- `misc/core.func` — common helpers (`msg_info`, `$STD`, `color`)
- `misc/install.func` — in-container install helpers
- `misc/tools.func` — app helpers (`fetch_and_deploy_gh_release`, `setup_*`)
- `misc/error_handler.func` — error traps
- `misc/vm.func` — VM-specific helpers
- `research/ProxmoxVED/misc/` — upstream reference
- `AGENTS.md` — contributor conventions (hook order, metadata format)
- `migration.md` — migration plan for code deltas
- `docs/script-ast.md` — AST parsing of scripts (token emission, hook
  detection, safety classification). Drives source rendering and the
  Jekyll plugin's per-page warnings.
