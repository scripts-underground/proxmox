"""Actual menu/runtime owners in cold bundles; only unrelated effects are inert."""
import errno
import hashlib
import json
import os
from pathlib import Path
import pty
import re
import select
import shlex
import signal
import subprocess
import sys
import tempfile
import time


PROMPT = b'Select [default=keep-current, timeout 10s]: '
WARNING = b"Invalid selection 'not-a-tag' - using default: keep-current"
DEFINITION = re.compile(r'(?m)^(?:function\s+)?msg_menu\s*\(\)\s*\{')
TOKEN = re.compile(r'\bmsg_menu\b')


def quote(value):
    return shlex.quote(str(value))


def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)


def check(checks, name, expected, actual):
    passed = expected == actual
    checks.append(dict(name=name, expected=expected, actual=actual, passed=passed))
    print(('PASS ' if passed else 'FAIL ') + name, flush=True)


def environment(work, case, verbose='no', silent=False, status=0):
    (case / 'home').mkdir(parents=True, exist_ok=True)
    env = dict(PATH='/usr/bin:/bin', HOME=str(case / 'home'), TMPDIR=str(work),
               BASH_ENV='/dev/null', TERM='xterm-256color', VERBOSE=verbose,
               BUILD_LOG=str(case / 'active.log'), DEBUG_LOGFILE=str(case / 'error.log'),
               DEV_MODE_KEEP='true', MENU_CASE=str(case), HOOK_STATUS=str(status))
    if silent:
        env['PHS_SILENT'] = '1'
    return env


def run_process(case, argv, env):
    # A new session also proves silent mode needs no inherited controlling TTY.
    with subprocess.Popen(argv, env=env, stdin=subprocess.DEVNULL,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          start_new_session=True) as child:
        try:
            stdout, stderr = child.communicate(timeout=30)
        except BaseException:
            try:
                os.killpg(child.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            stdout, stderr = child.communicate()
            (case / 'stdout').write_bytes(stdout)
            (case / 'stderr').write_bytes(stderr)
            raise
    (case / 'stdout').write_bytes(stdout)
    (case / 'stderr').write_bytes(stderr)
    write(case / 'process.json', json.dumps(dict(argv=argv, status=child.returncode)))
    return child.returncode, stdout, stderr


def run_pty(case, bundle, env, answer):
    """Wait for the real prompt before input, retaining /dev/tty through exit."""
    pid, master = pty.fork()
    if pid == 0:
        try:
            os.execve('/bin/bash', ['/bin/bash', str(bundle)], env)
        except BaseException:
            try:
                os.write(2, b'Unable to exec the cold menu bundle\n')
            finally:
                os._exit(126)
    transcript = bytearray()
    status = None
    prompted = sent = False
    terminal_open = True
    # This bounds waiting only; no assertion depends on elapsed execution time.
    deadline = time.monotonic() + 30
    try:
        while status is None or terminal_open:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError('cold menu PTY did not finish before the wait guard')
            ready, _, _ = select.select([master] if terminal_open else [], [], [], min(0.1, remaining))
            if ready:
                try:
                    data = os.read(master, 65536)
                except OSError as error:
                    if error.errno != errno.EIO:
                        raise
                    data = b''
                if data:
                    transcript.extend(data)
                else:
                    terminal_open = False
                if not prompted and PROMPT in transcript:
                    prompted = True
                    if answer is not None:
                        payload = answer
                        while payload:
                            written = os.write(master, payload)
                            payload = payload[written:]
                        sent = True
            # Keep the session leader unreaped while any descendant still owns
            # the terminal, so timeout cleanup cannot target a recycled group ID.
            if status is None and not terminal_open:
                waited, result = os.waitpid(pid, os.WNOHANG)
                if waited:
                    status = os.waitstatus_to_exitcode(result)
        return status, bytes(transcript), prompted, sent
    finally:
        try:
            if status is None:
                # This group belongs to pty.fork's new session, not the runner.
                try:
                    os.killpg(pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                _, result = os.waitpid(pid, 0)
                status = os.waitstatus_to_exitcode(result)
        finally:
            os.close(master)
            (case / 'terminal').write_bytes(transcript)
            write(case / 'process.json', json.dumps(dict(status=status, prompted=prompted, sent=sent)))


def source_closure(source, work, checks):
    """Discover callers, then use Bash declarations and the normal inventory."""
    definitions = []
    for path in sorted((source / 'misc').rglob('*.func')):
        definitions.extend([path.relative_to(source).as_posix()] * len(DEFINITION.findall(path.read_text())))
    check(checks, 'one shared definition, owned by core', ['misc/core.func'], definitions)
    inventories = {}
    for profile in ('lxc', 'addon'):
        case = work / ('inventory-' + profile)
        env = environment(work, case)
        code = f'set -euo pipefail; source {quote(source / "misc/bundle.func")}; _framework_library_inventory {profile}'
        rc, stdout, stderr = run_process(case, ['/bin/bash', '-c', code], env)
        check(checks, profile + ' actual inventory status', 0, rc)
        check(checks, profile + ' inventory diagnostics', '', stderr.decode())
        names = [line.split()[0] for line in stdout.decode().splitlines()]
        inventories[profile] = names
        owners = [name for name in names for _ in DEFINITION.findall((source / 'misc' / name).read_text())]
        check(checks, profile + ' inventory supplies exactly one menu owner', ['core.func'], owners)
        check(checks, profile + ' excludes creator library', False, 'build.func' in names)
    callers = []
    # No fixed slug list: a newly maintained caller must satisfy this same closure.
    for path in sorted((source / 'scripts').rglob('*.sh')):
        text = path.read_text()
        source_lines = [number for number, line in enumerate(text.splitlines(), 1)
                        if not line.lstrip().startswith('#') and TOKEN.search(line)]
        if not source_lines:
            continue
        relative = path.relative_to(source).as_posix()
        profile = path.parent.name
        check(checks, relative + ' has a frozen runtime profile', True, profile in inventories)
        if profile not in inventories:
            continue
        case = work / 'callers' / profile / path.stem
        env = environment(work, case)
        # Maintained app sources declare hooks/settings. Suppress only their
        # bootstrap transport, and discard that function before native declare -f.
        code = f'''
set -euo pipefail
curl() {{
  case "${{!#}}" in
    */misc/bootstrap/{'addon_lxc' if profile == 'addon' else 'lxc'})
      printf '%s\\n' "${{!#}}" >> "$MENU_CASE/bootstrap" ;;
    *) return 89 ;;
  esac
}}
source {quote(path)}
unset -f curl
declare -f
'''
        rc, stdout, stderr = run_process(case, ['/bin/bash', '-c', code], env)
        check(checks, relative + ' declaration extraction status', 0, rc)
        check(checks, relative + ' declaration extraction diagnostics', '', stderr.decode())
        declared = stdout.decode()
        calls = [line.strip() for line in declared.splitlines() if TOKEN.search(line)]
        transport = (case / 'bootstrap').read_text().splitlines() if (case / 'bootstrap').exists() else []
        check(checks, relative + ' bootstrap suppressed exactly once', 1, len(transport))
        check(checks, relative + ' actual declared callsites retained', len(source_lines), len(calls))
        check(checks, relative + ' does not define its own menu', [], DEFINITION.findall(declared))
        callers.append(dict(path=relative, source_lines=source_lines, declarations=calls,
                            profile=profile, inventory=inventories[profile]))
    check(checks, 'maintained menu callers discovered', True, bool(callers))
    write(work / 'source-closure.json', json.dumps(callers, indent=2))


def prepare_cache(source, work):
    # The menu, its display/read dependencies, locks, runner and error/pending
    # owners remain real. Only persistent state literals move to this disk root.
    cache = work / 'cache'
    core = (source / 'misc/core.func').read_text()
    for old, new in [('/var/lib/scripts-underground/update-pending', work / 'pending'),
                     ('/var/lib/scripts-underground/maintenance-locks', work / 'locks')]:
        core = core.replace(old, str(new))
    write(cache / 'core.func', core)
    for name in ('error_handler.func', 'ssh-access.func', 'addon_lxc.func'):
        write(cache / name, (source / 'misc' / name).read_text())
    # No installation/package/cache cleanup effects are part of the menu proof.
    # The actual addon baseline may call these inert package declarations.
    write(cache / 'install.func', 'setup_lxc() { :; }\npkg_update() { :; }\n'
          'pkg_install() { :; }\ncleanup_lxc() { :; }\n')
    write(cache / 'tools.func', 'setup_uv() { :; }\nfetch_and_deploy_gh_release() { :; }\n')
    write(cache / 'github.func', 'clone_and_deploy_gh_commit() { :; }\n')
    return cache


def generate_bundle(source, work, cache, profile, checks):
    case = work / ('generate-' + profile)
    env = environment(work, case)
    bundle = work / ('update-' + profile)
    code = f'''
set -euo pipefail
source {quote(source / 'misc/bundle.func')}
APP=MenuProbe NSAPP=menu-{profile} APP_SLUG=menu-{profile} REPO_BASE=offline
var_lxc_tmpdir={quote(work)}
var_addon_tmpdir={quote(work)}
update_script() {{
  if declare -F build_container > /dev/null; then return 91; fi
  local selected
  selected=$(msg_menu "Frozen update choices" \\
    keep-current "Keep current payload" refresh-now "Refresh payload")
  printf '%s' "$selected" > "$MENU_CASE/result"
  printf '%s:%s\\n' "${{UPDATE_FORCE:-none}}" "${{FORCE_DEPLOY:-none}}" > "$MENU_CASE/force"
  printf '%s' "$STD" > "$MENU_CASE/std"
  printf 'continued\\n' > "$MENU_CASE/continued"
  return "${{HOOK_STATUS:-0}}"
}}
_bundle_contents {profile} update update_script {quote(cache)} --requirements 0 0 -- \\
  'run_update_script "$@"' > {quote(bundle)}
'''
    rc, _, stderr = run_process(case, ['/bin/bash', '-c', code], env)
    check(checks, profile + ' real bundle generation status', 0, rc)
    check(checks, profile + ' real bundle generation diagnostics', '', stderr.decode())
    return bundle


def read_optional(path):
    return path.read_bytes().decode() if path.exists() else None


def assert_outcome(checks, name, case, pending, status, expected_status, selected, verbose, force):
    check(checks, name + ' exact hook status', expected_status, status)
    check(checks, name + ' exact captured tag, without display output', selected, read_optional(case / 'result'))
    check(checks, name + ' execution continues after selection', 'continued\n', read_optional(case / 'continued'))
    check(checks, name + ' actual STD initialization', '' if verbose == 'yes' else 'silent', read_optional(case / 'std'))
    check(checks, name + ' force context', force + '\n', read_optional(case / 'force'))
    check(checks, name + ' exact pending outcome', 'normal\n' if expected_status else None, read_optional(pending))


def bundle_cases(work, profile, bundle, checks):
    pending = work / 'pending' / ('menu-' + profile)
    frozen = hashlib.sha256(bundle.read_bytes()).hexdigest()
    for verbose in ('no', 'yes'):
        for label, expected_status, force in [('silent', 0, 'none:none'),
                                              ('failure', 37, 'none:none'),
                                              ('retry', 0, '1:1')]:
            name = profile + '-' + verbose + '-' + label
            case = work / name
            env = environment(work, case, verbose, True, expected_status)
            rc, stdout, stderr = run_process(case, ['/bin/bash', str(bundle)], env)
            assert_outcome(checks, name, case, pending, rc, expected_status, 'keep-current', verbose, force)
            check(checks, name + ' silent mode emits no menu prompt', False, PROMPT in stdout + stderr)
            check(checks, name + ' frozen bytes unchanged', frozen, hashlib.sha256(bundle.read_bytes()).hexdigest())
            if label == 'retry':
                check(checks, name + ' actual pending retry diagnostic', True, b'redoing it' in stderr)
        for label, answer, selected in [('nondefault', b'refresh-now\n', 'refresh-now'),
                                         ('empty', b'\n', 'keep-current'),
                                         ('invalid', b'not-a-tag\n', 'keep-current'),
                                         ('timeout', None, 'keep-current')]:
            name = profile + '-' + verbose + '-' + label
            case = work / name
            env = environment(work, case, verbose)
            rc, transcript, prompted, sent = run_pty(case, bundle, env, answer)
            assert_outcome(checks, name, case, pending, rc, 0, selected, verbose, 'none:none')
            check(checks, name + ' real prompt observed before input', True, prompted)
            check(checks, name + ' input supplied only when requested', answer is not None, sent)
            for description in (b'Frozen update choices', b'* keep-current) Keep current payload',
                                b'refresh-now) Refresh payload'):
                check(checks, name + ' terminal contains ' + description.decode(), True, description in transcript)
            check(checks, name + ' invalid-choice diagnostic', label == 'invalid', WARNING in transcript)
            check(checks, name + ' frozen bytes unchanged', frozen, hashlib.sha256(bundle.read_bytes()).hexdigest())


def main():
    source = Path(sys.argv[1]).resolve()
    work = Path(tempfile.mkdtemp(prefix='update-menu.', dir=os.environ['TMPDIR']))
    print('Menu evidence: ' + str(work), flush=True)
    checks = []
    try:
        source_closure(source, work, checks)
        cache = prepare_cache(source, work)
        for profile in ('lxc', 'addon'):
            bundle = generate_bundle(source, work, cache, profile, checks)
            if not all(item['passed'] for item in checks):
                break
            bundle_cases(work, profile, bundle, checks)
    except Exception as error:
        check(checks, 'fixture completed without an infrastructure exception', None,
              type(error).__name__ + ': ' + str(error))
    finally:
        write(work / 'checks.json', json.dumps(checks, indent=2))
    failures = sum(not item['passed'] for item in checks)
    print(f'{len(checks)} menu checks; {failures} failure(s)', flush=True)
    return 1 if failures else 0


if __name__ == '__main__':
    raise SystemExit(main())
