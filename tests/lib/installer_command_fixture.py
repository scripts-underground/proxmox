"""Original login/emitter blocks; native shells and publication, controlled HTTP.

The login model checks exact su operands/stdin, not PAM or target-user identity.
installer-login-native owns that proof. Emitted updaters run in a fresh env -i
process with only executable HTTP/fault fixtures and an explicit disk TMPDIR.
"""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from installer_consumer_fixture import Caller, source_block


SOURCE = Path(__file__).resolve().parents[2]
HOMEBREW_URL = 'https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh'
SEERR_URL = 'https://raw.githubusercontent.com/community-scripts/ProxmoxVE/main/ct/seerr.sh'
HOMEBREW = Caller('homebrew', '  homebrew_run_installer() {', '  msg_ok "Installed Homebrew"', (), kind='addon')
JELLYSEERR = Caller('jellyseerr', '    msg_info "Switching update script to Seerr"',
                   '    msg_warn "Please type', (), hook='update_script')
OUTCOMES = (('none', 0), ('transfer', 17), ('partial', 17), ('empty', 65), ('interpreter', 43))

# This is an executable file so the standalone updater cannot borrow a function.
HTTP = r'''#!/bin/bash
set -euo pipefail
[[ $# == 4 && "$1" == -fsSL && "$2" == -o && "$4" == "$EXPECTED_URL" ]] || exit 91
printf '%s\0' "$@" > "$CASE/http-argv"
printf '%s' "$3" > "$CASE/download"
stat -c %a -- "${3%/*}" > "$CASE/stage-mode"
[[ "$FAULT" != transfer ]] || exit 17
if [[ "$FAULT" == empty ]]; then : > "$3"; exit 0; fi
cp -- "$CASE/payload" "$3"
[[ "$FAULT" != partial ]] || exit 17
printf 'completed\n' > "$CASE/http-completed"
'''

LOGIN_MODEL = r'''
su() {
  [[ $# == 4 && "$1" == - && "$2" == "$BREW_USER" && "$3" == -c ]] || return 92
  [[ "$4" == 'NONINTERACTIVE=1 /bin/bash -s --' ]] || return 93
  [[ -f "$CASE/http-completed" ]] || return 94
  local input
  input=$(readlink /proc/self/fd/0) || return $?
  [[ "$input" == "$(cat "$CASE/download")" && -f "$input" ]] || return 95
  cmp -- "$input" "$CASE/payload" || return $?
  printf '%s\0' "$@" > "$CASE/su-argv"
  command /bin/bash -c "$4"
}
'''

EMISSION_FAULTS = r'''
mktemp() {
  [[ "$EMIT_FAULT" != allocation ]] || return 60
  command mktemp "$@"
}
printf() {
  case "$EMIT_FAULT:$1" in
    header:'#!/usr/bin/env bash\n'*|printer:'%s\n'|body:'run_downloaded_script %q %q\nexit "$?"\n')
      if [[ "$EMIT_FAULT" != printer || "${2:-}" == 'msg_error() {'* ]]; then
        builtin printf '# incomplete\n'
        return 61
      fi
      ;;
  esac
  builtin printf "$@"
}
declare() {
  if [[ "$EMIT_FAULT" == definition && "$*" == '-f run_downloaded_script _tools_stage_dir _tools_mount_of' ]]; then
    builtin printf 'run_downloaded_script() { :; }\n'
    return 62
  fi
  builtin declare "$@"
}
chmod() {
  [[ "$EMIT_FAULT" != chmod ]] || return 63
  command chmod "$@"
}
mv() {
  [[ "$EMIT_FAULT" != publication ]] || return 64
  command mv "$@"
}
'''


def installer_payload(login=False):
    """Record the actual Bash consumer, including the end of the source stream."""
    prefix = '' if login else 'cmp -- "$0" "$CASE/payload"\n'
    return r'''#!/bin/bash
set -euo pipefail
# SOURCE_BYTES_MUST_NOT_BE_LOGGED
''' + prefix + r'''
[[ -f "$CASE/http-completed" ]]
printf '%s' "$#" > "$CASE/argc"
if [[ $# -gt 0 ]]; then printf '%s\0' "$@" > "$CASE/argv"; else : > "$CASE/argv"; fi
printf '%s' "${NONINTERACTIVE:-}" > "$CASE/noninteractive"
printf 'begin\n' > "$CASE/consumer"
printf 'native-installer-stdout\n'
printf 'native-installer-stderr\n' >&2
''' + (': # complete source padding\n' * 256) + r'''
printf 'end\000tail\n' >> "$CASE/consumer"
[[ "$FAULT" != interpreter ]] || exit 43
'''


class InstallerCommandConsumers(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.work = Path(tempfile.mkdtemp(prefix='installer-command.', dir=os.environ['TMPDIR']))
        print('Installer command evidence: ' + str(cls.work), flush=True)

    def prepare(self, fault='none', mode='no', login=False):
        case = Path(tempfile.mkdtemp(prefix=self._testMethodName + '.', dir=self.work))
        for name in ('tmp', 'bin', 'published', 'home'):
            (case / name).mkdir()
        (case / 'bin/curl').write_text(HTTP)
        (case / 'bin/curl').chmod(0o755)
        (case / 'payload').write_text(installer_payload(login))
        (case / 'build.log').touch()
        (case / 'published/update').write_bytes(b'previous updater\n')
        (case / 'published/update').chmod(0o751)
        (case / 'published/.update.foreign').write_bytes(b'foreign stage\n')
        env = dict(PATH=str(case / 'bin') + ':/usr/sbin:/usr/bin:/sbin:/bin',
                   HOME=str(case / 'home'), TMPDIR=str(case / 'tmp'), CASE=str(case),
                   SOURCE=str(SOURCE), INSTALL_LOG=str(case / 'build.log'), VERBOSE=mode,
                   DEV_MODE_DRYRUN='false', DEV_MODE_TRACE='false', FAULT=fault,
                   EXPECTED_URL=HOMEBREW_URL if login else SEERR_URL,
                   BREW_USER='selected-fixture-user', EMIT_FAULT='none')
        return case, env

    def run_process(self, case, env, command, label):
        result = subprocess.run(['/usr/bin/env', '-i', *(key + '=' + value for key, value in env.items()),
                                 *command], input=b'', capture_output=True, timeout=20, cwd=case)
        (case / (label + '.stdout')).write_bytes(result.stdout)
        (case / (label + '.stderr')).write_bytes(result.stderr)
        (case / (label + '.json')).write_text(json.dumps({'status': result.returncode}))
        return result

    def write_driver(self, case, block, model=''):
        driver = r'''set -eEuo pipefail
source "$SOURCE/misc/core.func"
source "$SOURCE/misc/tools.func"
set_std_mode
msg_info() { :; }
msg_ok() { printf '%s\n' "$*" >> "$CASE/completion-messages"; }
msg_warn() { :; }
'''
        (case / 'driver.sh').write_text(driver + model + '\noriginal_block() {\n' + block +
                                       '\n}\noriginal_block\nprintf success > "$CASE/success"\n')

    def assert_transfer(self, case, fault, expected, result, *, login=False, quiet=False):
        self.assertEqual(result.returncode, expected, result.stderr + result.stdout)
        executed = fault in ('none', 'interpreter')
        download = Path((case / 'download').read_text())
        self.assertEqual((case / 'http-argv').read_bytes(), b'\0'.join(os.fsencode(item) for item in (
            '-fsSL', '-o', str(download), HOMEBREW_URL if login else SEERR_URL)) + b'\0')
        self.assertEqual(download.parent.parent, case / 'tmp')
        self.assertFalse(download.parent.exists())
        self.assertEqual((case / 'stage-mode').read_text(), '700\n')
        self.assertEqual(list((case / 'tmp').iterdir()), [])
        self.assertEqual((case / 'consumer').exists(), executed)
        if executed:
            self.assertEqual((case / 'argc').read_text(), '0')
            self.assertEqual((case / 'argv').read_bytes(), b'')
            self.assertEqual((case / 'consumer').read_bytes(), b'begin\nend\x00tail\n')
            self.assertEqual((case / 'noninteractive').read_text(), '1' if login else '')
        else:
            self.assertFalse((case / 'argc').exists())
        log = (case / 'build.log').read_bytes()
        for token, output in ((b'native-installer-stdout\n', result.stdout),
                              (b'native-installer-stderr\n', result.stderr)):
            self.assertEqual(output.count(token), int(executed and not quiet))
            self.assertEqual(log.count(token), int(executed and quiet))
        self.assertNotIn(b'SOURCE_BYTES_MUST_NOT_BE_LOGGED', log + result.stdout + result.stderr)

    def test_homebrew_original_adapter_completes_transfer_before_login(self):
        for mode in ('no', 'yes'):
            for fault, expected in OUTCOMES:
                with self.subTest(mode=mode, fault=fault):
                    case, env = self.prepare(fault, mode, login=True)
                    block = source_block(HOMEBREW, case)
                    self.write_driver(case, block, LOGIN_MODEL)
                    result = self.run_process(case, env, ['/bin/bash', str(case / 'driver.sh')], 'login')
                    self.assert_transfer(case, fault, expected, result, login=True, quiet=mode == 'no')
                    self.assertEqual((case / 'success').exists(), expected == 0)
                    self.assertEqual((case / 'su-argv').exists(), fault in ('none', 'interpreter'))
                    if (case / 'su-argv').exists():
                        self.assertEqual((case / 'su-argv').read_bytes(),
                                         b'-\0selected-fixture-user\0-c\0NONINTERACTIVE=1 /bin/bash -s --\0')

    def emit(self, case, env, fault='none'):
        block = source_block(JELLYSEERR, case)
        (case / 'usr-bin').mkdir(exist_ok=True)
        block = block.replace('/usr/local/sbin/', str(case / 'published') + '/')
        block = block.replace('/usr/bin/update', str(case / 'usr-bin/update'))
        model = EMISSION_FAULTS
        if fault.startswith('missing-'):
            name = 'run_downloaded_script' if fault == 'missing-transport' else '_tools_stage_dir'
            model += '\nunset -f ' + name + '\n'
        # Compare the standalone closure with the actual loaded helper definitions.
        model += '\nbuiltin declare -f run_downloaded_script _tools_stage_dir _tools_mount_of > "$CASE/expected-functions" || true\n'
        self.write_driver(case, block, model)
        return self.run_process(case, dict(env, EMIT_FAULT=fault),
                                ['/bin/bash', str(case / 'driver.sh')], 'emission')

    def assert_publication_namespace(self, case):
        self.assertEqual(sorted(path.name for path in (case / 'published').iterdir()),
                         ['.update.foreign', 'update'])
        self.assertEqual((case / 'published/.update.foreign').read_bytes(), b'foreign stage\n')

    def test_jellyseerr_emits_then_fresh_command_consumes_completed_source(self):
        for fault, expected in OUTCOMES:
            with self.subTest(fault=fault):
                case, env = self.prepare(fault, mode='yes')
                emitted = self.emit(case, env)
                self.assertEqual(emitted.returncode, 0, emitted.stderr + emitted.stdout)
                self.assertTrue((case / 'success').exists())
                self.assertEqual((case / 'completion-messages').read_text(), 'Switched update script to Seerr\n')
                self.assertFalse((case / 'http-argv').exists())
                self.assertFalse((case / 'consumer').exists())
                command = case / 'published/update'
                text = command.read_text()
                self.assertTrue(text.startswith('#!/usr/bin/env bash\n'))
                self.assertIn((case / 'expected-functions').read_text(), text)
                self.assertEqual(command.stat().st_mode & 0o777, 0o755)
                self.assertEqual(os.readlink(case / 'usr-bin/update'), str(command))
                self.assert_publication_namespace(case)
                # No SOURCE, framework environment or exported shell function enters this process.
                clean = {key: env[key] for key in ('PATH', 'HOME', 'TMPDIR', 'CASE', 'FAULT', 'EXPECTED_URL')}
                result = self.run_process(case, clean, [str(command)], 'standalone')
                self.assert_transfer(case, fault, expected, result)
                self.assertEqual(command.read_text(), text)

    def test_jellyseerr_failed_emission_mode_or_publication_keeps_old_command(self):
        for fault, expected in (('allocation', 60), ('header', 61), ('printer', 61), ('body', 61), ('definition', 62),
                                ('chmod', 63), ('publication', 64),
                                ('missing-transport', 1), ('missing-stage', 1)):
            with self.subTest(fault=fault):
                case, env = self.prepare()
                result = self.emit(case, env, fault)
                self.assertEqual(result.returncode, expected, result.stderr + result.stdout)
                self.assertEqual((case / 'published/update').read_bytes(), b'previous updater\n')
                self.assertEqual((case / 'published/update').stat().st_mode & 0o777, 0o751)
                self.assert_publication_namespace(case)
                for name in ('success', 'http-argv', 'consumer', 'completion-messages'):
                    self.assertFalse((case / name).exists(), name)
