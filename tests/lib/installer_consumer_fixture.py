"""Original installer blocks with native interpreters and controlled setup effects.

The Home Assistant and Coolify/Dokploy lifecycle cases live in runtime-hooks.
These cases isolate invocation contracts in the other hooks, including the
hook-local adapters. They do not substitute the shared transport owner or claim
that the rest of each third-party application has been installed.
"""
from dataclasses import dataclass, field
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest


SOURCE = Path(__file__).resolve().parents[2]


@dataclass(frozen=True)
class Invocation:
    url: str
    interpreter: str = 'bash'
    args: tuple = ()
    env: dict = field(default_factory=dict)


@dataclass(frozen=True)
class Caller:
    app: str
    start: str
    end: str
    calls: tuple
    hook: str = 'install_script'
    kind: str = 'lxc'
    output: str = 'std'
    cwd: str = ''
    prompt: bool = False


BUN = 'https://bun.sh/install'
DENO = 'https://deno.land/install.sh'
CALLERS = (
    Caller('hermesagent', '  msg_info "Configuring Service Environment"',
           '  chown -R hermes:hermes',
           (Invocation('https://hermes-agent.nousresearch.com/install.sh', args=(
               '--skip-setup', '--hermes-home', '/home/hermes/.hermes',
               '--dir', '/home/hermes/.hermes/hermes-agent'), env={
                   'HOME': '/home/hermes', 'npm_config_yes': 'true',
                   'NODE_OPTIONS': '--max-old-space-size=128',
                   'PATH': '/home/hermes/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin'}),),
           prompt=True),
    Caller('mattermost', '  mattermost_installer() {', '  $STD apt update',
           (Invocation('https://deb.packages.mattermost.com/repo-setup.sh', args=('mattermost',)),),
           output='stderr'),
    Caller('metube', '  msg_info "Installing Deno"', '  msg_ok "Installed Deno"',
           (Invocation(DENO, 'sh', ('-y',), {'DENO_INSTALL': '/usr/local'}),)),
    Caller('metube', '  if [[ ":$PATH:"', '  NODE_VERSION=',
           (Invocation(DENO, 'sh', ('-y',), {'DENO_INSTALL': '/usr/local'}),), hook='update_script'),
    Caller('netdata', '  msg_info "Installing Netdata"', '  msg_ok "Installed Netdata"',
           (Invocation('https://get.netdata.cloud/kickstart.sh', args=(
               '--non-interactive', '--disable-telemetry')),), output='terminal'),
    Caller('netdata', '  msg_info "Updating ${APP}"', '  msg_ok "Updated successfully!"',
           (Invocation('https://get.netdata.cloud/kickstart.sh', args=(
               '--non-interactive', '--disable-telemetry', '--reinstall')),),
           hook='update_script', output='terminal'),
    Caller('yubal', '  msg_info "Installing Bun"', '  msg_info "Creating directories"',
           (Invocation(BUN, env={'BUN_INSTALL': '/opt/bun', 'DENO_INSTALL': 'caller-deno'}),
            Invocation(DENO, 'sh', ('-y',), {'BUN_INSTALL': '/opt/bun', 'DENO_INSTALL': '/usr/local'}))),
    Caller('gitea-mirror', '  msg_info "Installing Bun"', '  msg_ok "Installed Bun"',
           (Invocation(BUN, env={'BUN_INSTALL': '/opt/bun'}),)),
    Caller('gitea-mirror', '    msg_info "Installing Bun"', '    msg_ok "Installed Bun"',
           (Invocation(BUN, env={'BUN_INSTALL': '/opt/bun'}),), hook='update_script'),
    Caller('localagi', '  msg_info "Installing Bun"', '  msg_ok "Installed Bun"',
           (Invocation(BUN, env={'BUN_INSTALL': '/root/.bun'}),)),
    Caller('rackula', '  msg_info "Installing Bun"', '  msg_ok "Installed Bun"',
           (Invocation(BUN, env={'BUN_INSTALL': '/opt/bun'}),)),
    Caller('zerobyte', '  msg_info "Installing Bun"', '  msg_ok "Installed Bun"',
           (Invocation(BUN, env={'BUN_INSTALL': '/root/.bun'}),)),
    Caller('degoog', '  msg_info "Installing Bun"', '  msg_ok "Installed Bun"',
           (Invocation(BUN, env={'BUN_INSTALL': ''}),)),
    Caller('casaos', '  msg_info "Installing CasaOS (Patience)"', '  msg_ok "Installed CasaOS"',
           (Invocation('https://get.casaos.io/'),)),
    Caller('channels', '  msg_info "Installing Channels DVR Server (Patience)"',
           '  msg_ok "Installed Channels DVR Server"',
           (Invocation('https://getchannels.com/dvr/setup.sh'),), cwd='/opt'),
    Caller('runtipi', '  msg_info "Installing ${APP} (Patience)"', '  msg_ok "Installed ${APP}"',
           (Invocation('https://raw.githubusercontent.com/runtipi/runtipi/master/scripts/install.sh'),), cwd='/opt'),
    Caller('iobroker', '  msg_info "Installing ioBroker (Patience)"', '  msg_ok "Installed ioBroker"',
           (Invocation('https://iobroker.net/install.sh'),)),
    Caller('nextcloudpi', '  msg_info "Installing NextCloudPi (Patience)"', '  msg_ok "Installed NextCloudPi"',
           (Invocation('https://raw.githubusercontent.com/nextcloud/nextcloudpi/master/install.sh'),)),
    Caller('swizzin', '  msg_warn "WARNING:', '', (Invocation('https://s5n.sh'),),
           output='terminal', prompt=True),
    Caller('yunohost', '  msg_info "Installing YunoHost (Patience)"', '  msg_ok "Installed YunoHost"',
           (Invocation('https://install.yunohost.org', args=('-a',)),)),
    Caller('crowdsec', '  msg_info "Setting up ${APP} Repository"', '  msg_ok "Setup ${APP} Repository"',
           (Invocation('https://install.crowdsec.net'),), kind='addon'),
    Caller('pyenv', '  export PYENV_ROOT=', '  # Shell setup per upstream docs.',
           (Invocation('https://pyenv.run', env={'PYENV_ROOT': '{case}/pyenv root'}),), kind='addon'),
    Caller('homeassistant', '  msg_info "Installing Docker $DOCKER_LATEST_VERSION"',
            '  msg_ok "Installed Docker $DOCKER_LATEST_VERSION"',
            (Invocation('https://get.docker.com', 'sh'),)),
    Caller('pihole', '  msg_info "Installing Pi-hole"', '  msg_info "Configuring Web Interface"',
           (Invocation('https://install.pi-hole.net', args=('--unattended',)),)),
    Caller('pialert', '  msg_info "Updating PiAlert"', '  msg_ok "Updated successfully!"',
           (Invocation('https://github.com/leiweibau/Pi.Alert/raw/main/install/pialert_update.sh',
                       args=('--lxc',)),), hook='update_script', output='terminal'),
    Caller('mysql', '  read -r -p "${TAB3}Would you like to add PhpMyAdmin?', '',
           (Invocation('https://raw.githubusercontent.com/community-scripts/ProxmoxVE/main/tools/addon/phpmyadmin.sh'),),
           output='terminal', prompt=True),
)

PAYLOAD = r'''#!/bin/sh
set -eu
# SOURCE_BYTES_MUST_NOT_BE_LOGGED
cmp -- "$0" "$CASE/payload"
record="$CASE/record-$INSTALLER_SLOT"
mkdir -- "$record"
printf '%s' "$#" > "$record/argc"
if [ "$#" -gt 0 ]; then printf '%s\0' "$@" > "$record/argv"; else : > "$record/argv"; fi
printf '%s\0' "$0" > "$record/path"
printf '%s' "$PWD" > "$record/cwd"
printf '%s' "${BASH_VERSION:-}" > "$record/bash-version"
printf '%s\0' "$HOME" "$PATH" "${BUN_INSTALL:-}" "${DENO_INSTALL:-}" "${PYENV_ROOT:-}" "${npm_config_yes:-}" "${NODE_OPTIONS:-}" > "$record/env"
printf '%s\n' "$$" > "$record/pid"
ps -o sid= -p "$$" > "$record/sid"
cat > "$record/stdin"
printf 'native-installer-stdout\n'
printf 'native-installer-stderr\n' >&2
printf 'consumer bytes\000tail\n' > "$record/consumer"
[ "$ACTIVE_FAULT" != interpreter ] || exit 43
'''

MODELS = r'''
msg_info() { :; }
msg_ok() { :; }
msg_warn() { :; }
msg_error() { :; }
msg_custom() { :; }
systemctl() { printf '%s\n' "$*" >> "$CASE/services"; }
apt() { :; }
apt-cache() { return 0; }
install_packages_with_retry() { :; }
setup_uv() { :; }
command() {
  # Exercise the missing-Deno branch independently of guest-installed tools.
  if [[ "$*" == '-v deno' ]]; then return 1; fi
  if [[ "$1" == -* ]]; then builtin command "$@"; return; fi
  # "builtin command" would exit on a failure that the caller handles with if.
  local program
  program=$(type -P -- "$1") || return 127
  shift
  "$program" "$@"
}
curl() {
  if [[ "$*" == '-fsSLo /usr/share/keyrings/deb.sury.org-php.gpg https://packages.sury.org/php/apt.gpg' ]]; then
    return 0
  fi
  [[ $# == 4 && "$1" == -fsSL && "$2" == -o ]] || return 91
  local slot
  slot=$(wc -l < "$CASE/requests")
  slot=$((slot + 1))
  [[ "$4" == "$(sed -n "${slot}p" "$CASE/expected-urls")" ]] || return 92
  printf '%s\n' "$4" >> "$CASE/requests"
  printf '%s\n' "$3" >> "$CASE/downloads"
  export INSTALLER_SLOT=$slot ACTIVE_FAULT=none
  [[ "$slot" != "$FAIL_AT" ]] || ACTIVE_FAULT=$FAULT
  [[ "$ACTIVE_FAULT" != transfer ]] || return 17
  if [[ "$ACTIVE_FAULT" == empty ]]; then : > "$3"; return 0; fi
  command cp -- "$CASE/payload" "$3" || return $?
  [[ "$ACTIVE_FAULT" != partial ]] || return 17
}
setsid() {
  printf '%s\0' "$@" > "$CASE/setsid-argv"
  command setsid "$@"
}
sudo() {
  printf '%s\0' "$@" > "$CASE/sudo-argv"
  [[ "$1" == bash ]] || return 93
  command "$@"
}
'''


def source_block(caller, case):
    """Keep a contiguous original hook block; only relocate /etc file effects."""
    text = (SOURCE / 'scripts' / caller.kind / (caller.app + '.sh')).read_text()
    signature = 'function ' + caller.hook + '() {'
    if text.count(signature) != 1:
        raise AssertionError('Expected one original hook: ' + signature)
    tail = text.split(signature, 1)[1]
    hook = re.split(r'^function |^# framework bootstrap', tail, maxsplit=1, flags=re.M)[0]
    hook = hook.rsplit('\n}', 1)[0]
    if hook.count(caller.start) != 1:
        raise AssertionError('Ambiguous/missing block start: ' + caller.app + ':' + caller.start)
    block = hook[hook.index(caller.start):]
    if caller.end:
        if block.count(caller.end) != 1:
            raise AssertionError('Ambiguous/missing block end: ' + caller.app + ':' + caller.end)
        block = block[:block.index(caller.end)]
    # In particular, the Hermes child still sources the file the original hook
    # wrote. Its HOME, argv, PATH and setsid code are left byte-for-byte intact.
    return block.replace('/etc/', str(case / 'etc') + '/')


class InstallerConsumers(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.work = Path(tempfile.mkdtemp(prefix='installer-consumers.', dir=os.environ['TMPDIR']))
        print('Installer consumer evidence: ' + str(cls.work), flush=True)

    def invoke(self, caller, mode, fault, fail_at, answer=b'y\n'):
        case = Path(tempfile.mkdtemp(prefix=caller.app + '.' + caller.hook + '.', dir=self.work))
        for name in ('tmp', 'cwd with spaces', 'etc/default', 'etc/docker', 'local/bin', 'opt', 'home'):
            (case / name).mkdir(parents=True, exist_ok=True)
        for name in ('requests', 'downloads', 'build.log', 'home/.bashrc'):
            (case / name).touch()
        (case / 'payload').write_text(PAYLOAD)
        (case / 'expected-urls').write_text(''.join(call.url + '\n' for call in caller.calls))
        block = source_block(caller, case)
        (case / 'selected-hook.sh').write_text(block)
        driver = r'''set -eEuo pipefail
source "$SOURCE/misc/core.func"
source "$SOURCE/misc/tools.func"
set_std_mode
mount --bind "$CASE/opt" /opt
mount --bind "$CASE/local" /usr/local
'''
        driver += MODELS + '\noriginal_installer_block() {\n' + block + '\n}\n'
        driver += 'original_installer_block\nprintf success > "$CASE/success"\n'
        driver += 'printf "%s" "${DENO_INSTALL:-}" > "$CASE/deno-after"\n'
        (case / 'driver.sh').write_text(driver)
        # Deliberately omit /usr/local/bin so the real MeTube update branch runs.
        env = dict(PATH='/usr/sbin:/usr/bin:/sbin:/bin', HOME=str(case / 'home'),
                   TMPDIR=str(case / 'tmp'), SOURCE=str(SOURCE), CASE=str(case),
                   INSTALL_LOG=str(case / 'build.log'), VERBOSE=mode,
                   DEV_MODE_DRYRUN='false', DEV_MODE_TRACE='false', FAULT=fault,
                   FAIL_AT=str(fail_at), APP=caller.app, TAB3='', GATEWAY='', BGN='', CL='',
                   NODE_OPTIONS='--max-old-space-size=128', DOCKER_LATEST_VERSION='fixture',
                   var_addon_pyenv_root=str(case / 'pyenv root'))
        if caller.app == 'yubal':
            env['DENO_INSTALL'] = 'caller-deno'
        data = b'caller stdin\x00bytes\n'
        stdin = (answer if caller.prompt else b'') + data
        result = subprocess.run(['unshare', '--mount', '--propagation', 'private', '--',
                                 '/bin/bash', str(case / 'driver.sh')], env=env,
                                cwd=case / 'cwd with spaces', input=stdin,
                                capture_output=True, timeout=30)
        (case / 'stdout').write_bytes(result.stdout)
        (case / 'stderr').write_bytes(result.stderr)
        (case / 'result.json').write_text(json.dumps(dict(status=result.returncode, fault=fault,
                                                        fail_at=fail_at, mode=mode)))
        return case, result

    def nul_args(self, path):
        raw = path.read_bytes()
        if not raw:
            return []
        self.assertTrue(raw.endswith(b'\0'), path)
        return [os.fsdecode(value) for value in raw[:-1].split(b'\0')]

    def assert_native_call(self, caller, call, case, slot, download):
        record = case / ('record-' + str(slot))
        self.assertEqual((record / 'argc').read_text(), str(len(call.args)))
        self.assertEqual(self.nul_args(record / 'argv'), list(call.args))
        self.assertEqual(self.nul_args(record / 'path'), [download])
        self.assertEqual(bool((record / 'bash-version').read_text()), call.interpreter == 'bash')
        self.assertEqual((record / 'cwd').read_text(), caller.cwd or str(case / 'cwd with spaces'))
        keys = ('HOME', 'PATH', 'BUN_INSTALL', 'DENO_INSTALL', 'PYENV_ROOT', 'npm_config_yes', 'NODE_OPTIONS')
        actual = dict(zip(keys, self.nul_args(record / 'env'), strict=True))
        for key, value in call.env.items():
            self.assertEqual(actual[key], value.replace('{case}', str(case)), key)
        self.assertEqual((record / 'consumer').read_bytes(), b'consumer bytes\x00tail\n')
        self.assertEqual((record / 'stdin').read_bytes(), b'caller stdin\x00bytes\n' if slot == 1 else b'')
        if caller.app == 'hermesagent':
            argv = self.nul_args(case / 'setsid-argv')
            self.assertEqual(argv[:3], ['--wait', 'bash', '-c'])
            self.assertEqual(argv[4:], ['hermes-installer', download, *call.args])
            self.assertIn('exec bash "$@"', argv[3])
            self.assertEqual((record / 'pid').read_text().strip(), (record / 'sid').read_text().strip())
        if caller.app == 'mattermost':
            self.assertEqual(self.nul_args(case / 'sudo-argv'), ['bash', download, 'mattermost'])

    def assert_output(self, caller, mode, count, case, result):
        stdout, stderr, log = result.stdout, result.stderr, (case / 'build.log').read_bytes()
        quiet = caller.output == 'std' and mode == 'no'
        for token, terminal in ((b'native-installer-stdout\n', stdout), (b'native-installer-stderr\n', stderr)):
            suppressed = caller.output == 'stderr' and token == b'native-installer-stdout\n'
            self.assertEqual(terminal.count(token), 0 if quiet or suppressed else count)
            self.assertEqual(log.count(token), count if quiet else 0)
        self.assertNotIn(b'SOURCE_BYTES_MUST_NOT_BE_LOGGED', stdout + stderr + log)

    def test_original_installer_blocks(self):
        outcomes = (('none', 0), ('transfer', 17), ('partial', 17), ('empty', 65), ('interpreter', 43))
        for caller in CALLERS:
            for mode in ('no', 'yes'):
                for fault, expected in outcomes:
                    targets = (1,) if fault == 'none' else range(1, len(caller.calls) + 1)
                    for fail_at in targets:
                        with self.subTest(app=caller.app, hook=caller.hook, mode=mode, fault=fault, fail_at=fail_at):
                            case, result = self.invoke(caller, mode, fault, fail_at)
                            self.assertEqual(result.returncode, expected, result.stderr + result.stdout)
                            attempts = len(caller.calls) if expected == 0 else fail_at
                            executed = attempts - int(fault in ('transfer', 'partial', 'empty'))
                            self.assertEqual((case / 'requests').read_text().splitlines(),
                                             [call.url for call in caller.calls[:attempts]])
                            downloads = (case / 'downloads').read_text().splitlines()
                            self.assertEqual(len(downloads), attempts)
                            for slot, call in enumerate(caller.calls, 1):
                                if slot <= executed:
                                    self.assert_native_call(caller, call, case, slot, downloads[slot - 1])
                                else:
                                    self.assertFalse((case / ('record-' + str(slot))).exists())
                            for download in downloads:
                                self.assertEqual(Path(download).parent.parent, case / 'tmp')
                                self.assertFalse(Path(download).parent.exists())
                            self.assertEqual(list((case / 'tmp').iterdir()), [])
                            self.assertEqual((case / 'success').exists(), expected == 0)
                            if caller.app in ('hermesagent', 'mattermost') and executed == 0:
                                self.assertFalse((case / 'setsid-argv').exists())
                                self.assertFalse((case / 'sudo-argv').exists())
                            if caller.app == 'yubal' and expected == 0:
                                self.assertEqual((case / 'deno-after').read_text(), 'caller-deno')
                            if caller.app == 'mysql':
                                self.assertEqual((case / 'services').exists(), expected == 0)
                                if expected == 0:
                                    self.assertEqual((case / 'services').read_text(), 'enable -q --now mysql\n')
                            self.assert_output(caller, mode, executed, case, result)

    def test_mysql_declined_optional_installer_still_starts_service(self):
        caller = next(caller for caller in CALLERS if caller.app == 'mysql')
        for mode in ('no', 'yes'):
            for answer in (b'n\n', b'\n'):
                with self.subTest(mode=mode, answer=answer):
                    case, result = self.invoke(caller, mode, 'transfer', 1, answer=answer)
                    self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
                    self.assertEqual((case / 'requests').read_bytes(), b'')
                    self.assertEqual((case / 'downloads').read_bytes(), b'')
                    self.assertFalse((case / 'record-1').exists())
                    self.assertTrue((case / 'success').exists())
                    self.assertEqual((case / 'services').read_text(), 'enable -q --now mysql\n')
