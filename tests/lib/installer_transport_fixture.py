"""Shared installer owner with native bash/sh, literal inputs and filesystem effects.

The public shell entrypoint admits the context and isolates mount/network state.
Only curl output and explicit cleanup/allocation failures are modeled here. Every
call cold-loads the actual tools/core definitions; no model supplies the owner.
"""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from installer_consumer_fixture import InstallerConsumers
from installer_command_fixture import InstallerCommandConsumers


SOURCE = Path(__file__).resolve().parents[2]
URL = 'https://fixture.invalid/installer?literal=a&b=two words'
PAYLOAD = r'''#!/bin/sh
set -eu
# SOURCE_BYTES_MUST_NOT_BE_LOGGED
cmp -- "$0" "$CASE/payload"
printf '%s' "$#" > "$CASE/argc"
printf '%s\0' "$@" > "$CASE/argv"
printf '%s\0' "$0" > "$CASE/script-path"
printf '%s' "$PWD" > "$CASE/cwd"
printf '%s' "$PRESERVED_VALUE" > "$CASE/env"
cat > "$CASE/stdin"
printf 'native-installer-stdout\n'
printf 'native-installer-stderr\n' >&2
printf 'consumer bytes\000tail\n' > "$CASE/consumer"
if [ "$PAYLOAD_MODE" = unexpected-content ]; then
  mkdir -- "${0%/*}/installer-owned"
  printf 'installer data\n' > "${0%/*}/installer-owned/keep"
fi
exit "$PAYLOAD_STATUS"
'''

MODEL = r'''
curl() {
  [[ $# == 4 && "$1" == -fsSL && "$2" == -o && "$4" == "$EXPECTED_URL" ]] || return 91
  local _fixture_file="$3"
  printf '%s\0' "$@" >> "$CASE/curl-argv"
  printf '%s' "$_fixture_file" > "$CASE/download-path"
  stat -c %a -- "${_fixture_file%/*}" > "$CASE/stage-mode" || return $?
  case "$TRANSFER_MODE" in
    failed-empty) return 17 ;;
    failed-partial) command cp -- "$CASE/payload" "$_fixture_file" || return $?; return 17 ;;
    empty) : > "$_fixture_file" ;;
    missing) return 0 ;;
    directory) command mkdir -- "$_fixture_file" ;;
    symlink) command ln -s -- "$CASE/payload" "$_fixture_file" ;;
    fifo) command mkfifo -- "$_fixture_file" ;;
    success) command cp -- "$CASE/payload" "$_fixture_file" ;;
    *) return 92 ;;
  esac
}
rm() {
  printf '%s\0' "$@" >> "$CASE/rm-argv"
  [[ "$CLEANUP_MODE" != rm ]] || return 73
  command rm "$@"
}
rmdir() {
  printf '%s\0' "$@" >> "$CASE/rmdir-argv"
  [[ "$CLEANUP_MODE" != rmdir ]] || return 74
  command rmdir "$@"
}
installer_adapter() {
  printf '%s\0' "$@" > "$CASE/adapter-argv"
  bash "$@"
}
'''

PRELUDE = r'''set -eEuo pipefail
source "$SOURCE/misc/core.func"
source "$SOURCE/misc/tools.func"
set_std_mode
trap 'printf "exit trap retained\n" > "$CASE/exit-trap"' EXIT
trap ': "caller ERR"' ERR
trap -p EXIT ERR > "$CASE/traps-before"
set +o > "$CASE/options-before"
umask 027
umask > "$CASE/umask-before"
url=caller-url interpreter=caller-interpreter file=caller-file stage=caller-stage status=caller-status
'''

CALL = r'''
if $STD run_downloaded_script "$@"; then
  rc=0
  printf 'success\n' > "$CASE/success"
else
  rc=$?
fi
printf '%s\0' "$url" "$interpreter" "$file" "$stage" "$status" > "$CASE/caller-locals"
trap -p EXIT ERR > "$CASE/traps-after"
set +o > "$CASE/options-after"
umask > "$CASE/umask-after"
exit "$rc"
'''


class InstallerTransport(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.work = Path(tempfile.mkdtemp(prefix='installer-transport.', dir=os.environ['TMPDIR']))
        print('Installer transport evidence: ' + str(cls.work), flush=True)

    def invoke(self, *, mode='no', transfer='success', interpreter='bash', args=(),
               payload_status=0, payload_mode='normal', cleanup='normal', operands=None,
               inject='', call=CALL):
        case = Path(tempfile.mkdtemp(prefix=self._testMethodName + '.', dir=self.work))
        for name in ('tmp', 'cwd with spaces'):
            (case / name).mkdir()
        (case / 'payload').write_text(PAYLOAD)
        (case / 'build.log').touch()
        env = dict(os.environ, SOURCE=str(SOURCE), CASE=str(case), TMPDIR=str(case / 'tmp'),
                   HOME=str(case), INSTALL_LOG=str(case / 'build.log'), VERBOSE=mode,
                   DEV_MODE_DRYRUN='false', DEV_MODE_TRACE='false', EXPECTED_URL=URL,
                   TRANSFER_MODE=transfer, PAYLOAD_MODE=payload_mode,
                   PAYLOAD_STATUS=str(payload_status), CLEANUP_MODE=cleanup,
                   PRESERVED_VALUE='literal environment\nvalue "quoted" \\ tail')
        for key in ('BASH_ENV', 'ENV', '_HOST_LOGFILE', '_CORE_FUNC_LOADED', 'SHELLOPTS', 'BASHOPTS'):
            env.pop(key, None)
        (case / 'driver.sh').write_text(PRELUDE + MODEL + inject + call)
        selected = [URL, interpreter, *args] if operands is None else operands
        result = subprocess.run(['/bin/bash', str(case / 'driver.sh'), *selected], env=env,
                                cwd=case / 'cwd with spaces', input=b'stdin\x00bytes\nlast line',
                                capture_output=True, timeout=20)
        (case / 'stdout').write_bytes(result.stdout)
        (case / 'stderr').write_bytes(result.stderr)
        (case / 'result.json').write_text(json.dumps(dict(status=result.returncode, operands=selected)))
        return case, result

    def nul_args(self, path):
        raw = path.read_bytes()
        self.assertTrue(raw.endswith(b'\0'))
        return [os.fsdecode(value) for value in raw[:-1].split(b'\0')]

    def assert_cleanup(self, case, *, retained=False, rm_failed=False):
        path = Path((case / 'download-path').read_text())
        self.assertEqual(self.nul_args(case / 'curl-argv'), ['-fsSL', '-o', str(path), URL])
        self.assertEqual(path.parent.parent, case / 'tmp')
        self.assertEqual((case / 'stage-mode').read_text().strip(), '700')
        self.assertEqual(self.nul_args(case / 'rm-argv'), ['-f', '--', str(path)])
        if rm_failed:
            self.assertFalse((case / 'rmdir-argv').exists())
        else:
            self.assertEqual(self.nul_args(case / 'rmdir-argv'), ['--', str(path.parent)])
        self.assertEqual(path.parent.exists(), retained)
        self.assertEqual(list((case / 'tmp').iterdir()), [path.parent] if retained else [])
        return path

    def assert_no_interpreter(self, case):
        for name in ('consumer', 'argv', 'script-path', 'success'):
            self.assertFalse((case / name).exists(), name)

    def assert_shell_state(self, case):
        self.assertEqual(self.nul_args(case / 'caller-locals'),
                         ['caller-url', 'caller-interpreter', 'caller-file', 'caller-stage', 'caller-status'])
        for name in ('traps', 'options', 'umask'):
            self.assertEqual((case / (name + '-before')).read_bytes(), (case / (name + '-after')).read_bytes())
        self.assertEqual((case / 'exit-trap').read_text(), 'exit trap retained\n')

    def diagnostics(self, case, result):
        return result.stdout + result.stderr + (case / 'build.log').read_bytes()

    def test_native_bash_sh_and_adapter_preserve_inputs_and_output_mode(self):
        args = ['', 'two words', 'quote\'"\\', '*?[abc]', '--', '-y', 'update', 'line\nend']
        for mode in ('no', 'yes'):
            for interpreter in ('bash', 'sh', 'installer_adapter'):
                with self.subTest(mode=mode, interpreter=interpreter):
                    case, result = self.invoke(mode=mode, interpreter=interpreter, args=args)
                    self.assertEqual(result.returncode, 0, self.diagnostics(case, result))
                    path = self.assert_cleanup(case)
                    self.assertEqual((case / 'argc').read_text(), str(len(args)))
                    self.assertEqual(self.nul_args(case / 'argv'), args)
                    self.assertEqual(self.nul_args(case / 'script-path'), [str(path)])
                    self.assertEqual((case / 'cwd').read_text(), str(case / 'cwd with spaces'))
                    self.assertEqual((case / 'env').read_text(), 'literal environment\nvalue "quoted" \\ tail')
                    self.assertEqual((case / 'stdin').read_bytes(), b'stdin\x00bytes\nlast line')
                    self.assertEqual((case / 'consumer').read_bytes(), b'consumer bytes\x00tail\n')
                    self.assertEqual((case / 'success').read_text(), 'success\n')
                    self.assert_shell_state(case)
                    if interpreter == 'installer_adapter':
                        self.assertEqual(self.nul_args(case / 'adapter-argv'), [str(path), *args])
                    if mode == 'no':
                        self.assertEqual((result.stdout, result.stderr), (b'', b''))
                        self.assertEqual((case / 'build.log').read_bytes(), b'native-installer-stdout\nnative-installer-stderr\n')
                    else:
                        self.assertEqual(result.stdout, b'native-installer-stdout\n')
                        self.assertEqual(result.stderr, b'native-installer-stderr\n')
                        self.assertEqual((case / 'build.log').read_bytes(), b'')
                    self.assertNotIn(b'SOURCE_BYTES_MUST_NOT_BE_LOGGED', self.diagnostics(case, result))

    def test_native_script_gets_no_arguments_when_none_supplied(self):
        case, result = self.invoke()
        self.assertEqual(result.returncode, 0, self.diagnostics(case, result))
        self.assertEqual((case / 'argc').read_text(), '0')
        self.assert_cleanup(case)

    def test_failed_transfer_never_executes_even_complete_looking_bytes(self):
        for mode in ('no', 'yes'):
            for transfer in ('failed-empty', 'failed-partial'):
                with self.subTest(mode=mode, transfer=transfer):
                    case, result = self.invoke(mode=mode, transfer=transfer)
                    self.assertEqual(result.returncode, 17, self.diagnostics(case, result))
                    self.assert_no_interpreter(case)
                    self.assert_cleanup(case)
                    self.assert_shell_state(case)

    def test_success_requires_nonempty_nonsymlink_regular_file(self):
        for mode in ('no', 'yes'):
            for transfer in ('empty', 'missing', 'symlink', 'fifo', 'directory'):
                with self.subTest(mode=mode, transfer=transfer):
                    case, result = self.invoke(mode=mode, transfer=transfer)
                    self.assertEqual(result.returncode, 65, self.diagnostics(case, result))
                    self.assert_no_interpreter(case)
                    self.assert_cleanup(case, retained=transfer == 'directory', rm_failed=transfer == 'directory')
                    self.assertEqual((case / 'payload').read_text(), PAYLOAD)
                    self.assertIn(b'nonempty regular file', self.diagnostics(case, result))

    def test_interpreter_failure_is_exact_and_cleanup_still_runs(self):
        for mode in ('no', 'yes'):
            for interpreter in ('bash', 'sh', 'installer_adapter'):
                with self.subTest(mode=mode, interpreter=interpreter):
                    case, result = self.invoke(mode=mode, interpreter=interpreter, payload_status=43)
                    self.assertEqual(result.returncode, 43, self.diagnostics(case, result))
                    self.assertEqual((case / 'consumer').read_bytes(), b'consumer bytes\x00tail\n')
                    self.assertFalse((case / 'success').exists())
                    self.assert_cleanup(case)
                    self.assert_shell_state(case)

    def test_missing_interpreter_retains_native_status(self):
        case, result = self.invoke(interpreter='installer-fixture-nonexistent-command')
        self.assertEqual(result.returncode, 127, self.diagnostics(case, result))
        self.assert_no_interpreter(case)
        self.assert_cleanup(case)

    def test_cleanup_only_failure_reports_retained_stage_and_exact_status(self):
        for cleanup, expected in (('rm', 73), ('rmdir', 74)):
            with self.subTest(cleanup=cleanup):
                case, result = self.invoke(cleanup=cleanup)
                self.assertEqual(result.returncode, expected, self.diagnostics(case, result))
                path = self.assert_cleanup(case, retained=True, rm_failed=cleanup == 'rm')
                self.assertEqual(path.exists(), cleanup == 'rm')
                self.assertIn(os.fsencode(path.parent), self.diagnostics(case, result))
                self.assertFalse((case / 'success').exists())

    def test_primary_failure_wins_over_cleanup_failure(self):
        for transfer, payload_status, expected in (('failed-partial', 0, 17), ('success', 43, 43)):
            for cleanup in ('rm', 'rmdir'):
                with self.subTest(transfer=transfer, cleanup=cleanup):
                    case, result = self.invoke(transfer=transfer, payload_status=payload_status, cleanup=cleanup)
                    self.assertEqual(result.returncode, expected, self.diagnostics(case, result))
                    path = self.assert_cleanup(case, retained=True, rm_failed=cleanup == 'rm')
                    self.assertIn(os.fsencode(path.parent), self.diagnostics(case, result))
                    self.assertFalse((case / 'success').exists())
                    if transfer != 'success':
                        self.assert_no_interpreter(case)

    def test_native_unexpected_installer_content_is_not_recursively_removed(self):
        for payload_status, expected in ((0, 1), (43, 43)):
            with self.subTest(payload_status=payload_status):
                case, result = self.invoke(payload_mode='unexpected-content', payload_status=payload_status)
                self.assertEqual(result.returncode, expected, self.diagnostics(case, result))
                path = self.assert_cleanup(case, retained=True)
                self.assertFalse(path.exists())
                self.assertEqual((path.parent / 'installer-owned/keep').read_text(), 'installer data\n')
                self.assertIn(os.fsencode(path.parent), self.diagnostics(case, result))
                self.assertFalse((case / 'success').exists())

    def test_arity_refuses_before_transfer_or_interpreter(self):
        for operands in ([], [URL], ['', 'bash'], [URL, '']):
            with self.subTest(operands=operands):
                case, result = self.invoke(operands=operands)
                self.assertEqual(result.returncode, 65, self.diagnostics(case, result))
                self.assert_no_interpreter(case)
                self.assertFalse((case / 'curl-argv').exists())
                self.assertEqual(list((case / 'tmp').iterdir()), [])
                self.assertIn(b'URL INTERPRETER', self.diagnostics(case, result))

    def test_stage_allocation_failure_prevents_transfer(self):
        case, result = self.invoke(inject='\nmktemp() { return 71; }\n')
        self.assertEqual(result.returncode, 71, self.diagnostics(case, result))
        self.assert_no_interpreter(case)
        self.assertFalse((case / 'curl-argv').exists())
        self.assertFalse((case / 'rm-argv').exists())
        self.assertEqual(list((case / 'tmp').iterdir()), [])

    def test_unhandled_failure_reaches_existing_errexit_boundary(self):
        call = '\n$STD run_downloaded_script "$@"\nprintf success > "$CASE/success"\n'
        for mode in ('no', 'yes'):
            for transfer, payload_status, expected in (('failed-partial', 0, 17), ('success', 43, 43)):
                with self.subTest(mode=mode, transfer=transfer):
                    case, result = self.invoke(mode=mode, transfer=transfer, payload_status=payload_status, call=call)
                    self.assertEqual(result.returncode, expected, self.diagnostics(case, result))
                    self.assertFalse((case / 'success').exists())
                    self.assert_cleanup(case)
                    self.assertEqual((case / 'exit-trap').read_text(), 'exit trap retained\n')


if __name__ == '__main__':
    unittest.main()
