"""Installer helpers and admitted native lifecycle tests; see tests/README.md."""

import fcntl
import functools
import hashlib
import http.server
import os
from pathlib import Path
import select
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from urllib.request import Request, urlopen


REPO = Path(__file__).resolve().parents[1]
APP = Path('/opt/proxmox-mcp')
STATE = Path('/var/lib/proxmox-mcp')
CONF = Path('/etc/proxmox-mcp')
UNIT = Path('/etc/systemd/system/proxmox-mcp.service')
ENABLE = UNIT.parent / 'multi-user.target.wants' / UNIT.name
DIST = '/services/mcp/dist/'
IDENTITY = b'proxmox-mcp: read-only LXC catalogue. POST /mcp (Streamable HTTP, JSON).'


class Source(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        name = self.path.removeprefix(DIST)
        if self.path.startswith(DIST):
            self.server.reads.append(name)
            if name == 'SHA256SUMS':
                self.reply(b''.join(
                    f'{hashlib.sha256(data).hexdigest()}  {file}\n'.encode()
                    for file, data in self.server.files.items()
                ))
                return
            if name == 'wrangler.json' and self.server.mode == 'switch':
                self.reply(b'{"name":"fixture-B","main":"worker-b.js","no_bundle":true}\n')
                return
            if name == 'worker.js' and self.server.mode == 'missing':
                self.send_error(404)
                return
            if name in self.server.files:
                self.reply(self.server.files[name])
                return
        super().do_GET()

    def reply(self, data):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *_args):
        pass


class InstallerHelpersTest(unittest.TestCase):
    def test_native_class_refuses_without_admission(self):
        # Invoke only the class gate, never the effecting test setup or body.
        result = subprocess.run(
            [sys.executable, '-B', '-c',
             'import runpy, sys; runpy.run_path(sys.argv[1])["InstallerTest"].setUpClass()', __file__],
            env={key: value for key, value in os.environ.items() if key != 'SU_TEST_CONTEXT'},
            capture_output=True, text=True, timeout=15,
        )
        self.assertEqual(result.returncode, 65, result.stdout + result.stderr)
        self.assertIn('CONTEXT_REFUSED: explicit SU_TEST_CONTEXT required', result.stderr)

    def test_native_fixture_refuses_overlap_through_cleanup(self):
        # Use the real fixture setup and cleanup stack, but no accounts, units,
        # installer commands or real installation paths.
        probe = r'''
import runpy, sys
from pathlib import Path
from unittest.mock import Mock, patch

fixture_type = runpy.run_path(sys.argv[1])['InstallerTest']
root = Path(sys.argv[2])
fixture = fixture_type()
def cleanup():
    if sys.argv[3] == 'hold':
        print('cleaning', flush=True)
        sys.stdin.readline()

with patch.dict(fixture_type.setUp.__globals__, REPO=root, **{
        name: root / name for name in ('APP', 'STATE', 'CONF', 'UNIT', 'ENABLE')}), \
        patch('subprocess.run', return_value=Mock(returncode=2)) as getent, \
        patch.object(fixture, 'clean_install', side_effect=cleanup) as clean:
    try:
        fixture.prepare_install_fixture(root)
    except RuntimeError as error:
        print(error)
        getent.assert_not_called()
        fixture.doCleanups()
        clean.assert_not_called()
        sys.exit(75)
    if not fixture.doCleanups():
        sys.exit(1)
    clean.assert_called_once()
'''
        with tempfile.TemporaryDirectory() as work:
            manifest = Path(work, '_site/agent/v1/manifest.json')
            manifest.parent.mkdir(parents=True)
            manifest.touch()
            argv = [sys.executable, '-B', '-c', probe, __file__, work]
            with subprocess.Popen(argv + ['hold'], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE, text=True) as first:
                try:
                    self.assertTrue(select.select([first.stdout], [], [], 10)[0], 'cleanup did not start')
                    line = first.stdout.readline()
                    self.assertEqual(line, 'cleaning\n', first.stderr.read() if not line else line)
                    second = subprocess.run(argv + ['probe'], capture_output=True, text=True, timeout=10)
                    self.assertEqual(second.returncode, 75, second.stdout + second.stderr)
                    self.assertIn('native installer fixture is busy', second.stdout)
                finally:
                    try:
                        stdout, stderr = first.communicate(input='\n', timeout=10)
                    except subprocess.TimeoutExpired:
                        first.kill()
                        first.communicate()
                        raise
                self.assertEqual(first.returncode, 0, stdout + stderr)
            next_run = subprocess.run(argv + ['probe'], capture_output=True, text=True, timeout=10)
            self.assertEqual(next_run.returncode, 0, next_run.stdout + next_run.stderr)

    def run_fixture(self, directory, commands, *, dispatch=None, menu_input='', **settings):
        script = (REPO / 'scripts/pve/proxmox-mcp.sh').read_text()
        helpers, bootstrap = script.split('\n# framework bootstrap\n', 1)
        fixtures = r'''
MCP_ROOT=$FIXTURE/app
MCP_CONFIG=$FIXTURE/config
MCP_STATE=$FIXTURE/state
MCP_UNIT=$FIXTURE/unit
msg_error() { printf '%s\n' "$*" >&2; }
msg_ok() { printf '%s\n' "$*"; }
msg_info() { :; }
stop_spinner() { echo spinner-stopped; }
load_functions() { trap stop_spinner EXIT TERM INT; }
dpkg() { echo amd64; }
app_maintenance_begin() {
  [[ "$1" == proxmox-mcp ]] || return 2
  exec {lock_fd}>> "$FIXTURE/lock"
  flock -n "$lock_fd" || { echo busy >&2; return 75; }
}
'''
        if dispatch is not None:
            # Keep the real dispatch and its traps. Stub the bootstrap and root check only.
            fixtures += 'curl() { [[ "${*: -1}" == */misc/bootstrap/pve ]]; }\n'
            bootstrap = bootstrap.replace('[[ "$EUID" -eq 0 ]] || fail "Run this script as root on a Proxmox host."', ':')
        return subprocess.run(['bash', '-c', '\n'.join((helpers, fixtures, commands, bootstrap if dispatch is not None else ''))],
                              env=dict(os.environ, FIXTURE=str(directory), PROXMOX_MCP_ACTION=dispatch or '', **settings),
                              input=menu_input, capture_output=True, text=True, timeout=15)

    def test_settings_reject_bad_artifact_bases_before_install(self):
        with tempfile.TemporaryDirectory() as work:
            for url in ('https://?', 'https://:443', 'https://[::g]/path', 'http://host:65536',
                        'https://host/path?query', 'https://host/path#fragment', 'http://999.1.1.1'):
                with self.subTest(url=url):
                    result = self.run_fixture(work, 'validate_settings', var_mcp_artifacts=url)
                    self.assertNotEqual(result.returncode, 0, result.stdout)
                    self.assertIn('var_mcp_artifacts', result.stderr)
            for url in ('https://example.org/prefix/', 'http://127.0.0.1:8100/prefix', 'http://[::1]:8100'):
                with self.subTest(url=url):
                    result = self.run_fixture(work, 'validate_settings', var_mcp_artifacts=url)
                    self.assertEqual(result.returncode, 0, result.stderr)

    def test_specific_bind_uses_saved_host_without_advertising_rejected_address(self):
        with tempfile.TemporaryDirectory() as work:
            config = Path(work) / 'config'
            config.mkdir()
            (config / '.dev.vars').write_text('ALLOWED_HOSTS=127.0.0.1\nexport ALLOWED_HOSTS = "mcp.example"\n')
            for bind, address in [('127.0.0.1', '127.0.0.1'), ('::1', '[::1]')]:
                with self.subTest(bind=bind):
                    result = self.run_fixture(work, r'''
systemd-run() { printf '%s\n' "$FIXTURE_BIND" 9000; }
systemctl() { return 0; }
curl() {
  case "${*: -1}" in
    "http://$FIXTURE_ADDRESS:9000/.well-known/celld/health")
      printf '%s\n%s' '{"ok":true}' 200 ;;
    "http://$FIXTURE_ADDRESS:9000/")
      [[ "${*: -2:1}" == 'Host: mcp.example' ]] || return 1
      printf '%s' 'proxmox-mcp: read-only LXC catalogue. POST /mcp (Streamable HTTP, JSON).' ;;
    *) return 1 ;;
  esac
}
sleep() { :; }
read_saved_listener
wait_for_service
post_install_script
''', FIXTURE_BIND=bind, FIXTURE_ADDRESS=address)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIn('Use the configured endpoint for mcp.example.', result.stdout)
                    self.assertNotIn('MCP URL:', result.stdout)

    def test_wait_for_service_requires_celld_health_before_worker_banner(self):
        health = '/.well-known/celld/health'
        for healthy_status in ('503', '302', '200'):
            with self.subTest(healthy_status=healthy_status), tempfile.TemporaryDirectory() as work:
                result = self.run_fixture(work, r'''
MCP_PROBE_ADDRESS=127.0.0.1
MCP_PORT=9000
MCP_PROBE_HOST=mcp.example
systemctl() { [[ "$*" == 'is-active --quiet proxmox-mcp' ]]; }
curl() {
  local path=${*: -1}
  path=${path#http://127.0.0.1:9000}
  printf '%s\n' "$path" >> "$FIXTURE/probes"
  case "$path" in
    /.well-known/celld/health)
      if [[ ! -e "$FIXTURE/probed" ]]; then
        touch "$FIXTURE/probed"
        return 22
      fi
      [[ "$HEALTH_STATUS" != 503 ]] || return 22
      printf '%s\n%s' '{"ok":true}' "$HEALTH_STATUS" ;;
    /) printf '%s' 'proxmox-mcp: read-only LXC catalogue. POST /mcp (Streamable HTTP, JSON).' ;;
    *) return 1 ;;
  esac
}
sleep() { :; }
wait_for_service
''', HEALTH_STATUS=healthy_status)
                probes = (Path(work) / 'probes').read_text().splitlines()
                if healthy_status == '200':
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(probes, [health, health, '/'])
                else:
                    self.assertEqual(result.returncode, 1, f'{result.stderr}; probes: {probes}')
                    self.assertIn('did not become ready', result.stderr)
                    self.assertTrue(probes)
                    self.assertEqual(set(probes), {health})

    def test_write_unit_disables_single_node_fleet_gate(self):
        with tempfile.TemporaryDirectory() as work:
            result = self.run_fixture(work, 'write_unit "$MCP_UNIT"')
            self.assertEqual(result.returncode, 0, result.stderr)
            unit = (Path(work) / 'unit').read_text().splitlines()
            self.assertIn('Environment=CELLD_READY_FLEET_GATE_MS=0', unit)

    def fixture_managed(self, work):
        app = Path(work) / 'app'
        app.mkdir()
        (app / '.managed').write_text('scripts-underground/proxmox-mcp\n')

    def test_curl_download_bounds_stalls_without_a_total_timeout(self):
        script = (REPO / 'scripts/pve/proxmox-mcp.sh').read_text()
        body = script.split('function curl_download() {\n', 1)[1].split('\n}', 1)[0]
        self.assertIn('--connect-timeout 10', body)
        self.assertIn('--speed-limit 1024', body)
        self.assertIn('--speed-time 15', body)
        self.assertNotIn('--max-time', body)

    def test_stalled_bundle_download_is_aborted_by_curl(self):
        stalled = threading.Event()
        release = threading.Event()

        class StalledSource(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(200)
                self.send_header('Content-Length', '100000')
                self.end_headers()
                self.wfile.write(b'x')
                stalled.set()
                release.wait(10)

            def log_message(self, *_args):
                pass

        with tempfile.TemporaryDirectory() as work, http.server.ThreadingHTTPServer(
            ('127.0.0.1', 0), StalledSource,
        ) as server:
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                result = self.run_fixture(work, r'''
MCP_STAGE=$FIXTURE
curl() {
  local -a args=()
  while (($#)); do
    if [[ "$1" == --speed-time ]]; then
      # Shorten the real curl low-speed window, without adding it if absent.
      args+=("$1" 1)
      shift 2
    else
      args+=("$1")
      shift
    fi
  done
  timeout --kill-after=1 5 curl "${args[@]}" --retry 0 --noproxy '*'
}
download_bundle
''', REPO_BASE=f'http://127.0.0.1:{server.server_port}')
            finally:
                release.set()
                server.shutdown()
                thread.join()
        self.assertTrue(stalled.is_set(), result.stderr)
        self.assertEqual(result.returncode, 28, result.stderr)
        self.assertIn('Operation too slow', result.stderr)

    def converge_fixture(self):
        return self.account_fixture() + r'''
download_payload() {
  MCP_STAGE=$(mktemp -d "$MCP_ROOT/.download.XXXXXX")
  if [[ "${FAULT:-}" == download ]]; then return 74; fi
  mkdir -p "$MCP_STAGE/next/celld" "$MCP_STAGE/next/app"
  for item in "${MCP_PAYLOAD[@]}"; do printf '%s\n' "${GENERATION:-first}" > "$MCP_STAGE/next/$item"; done
}
install() {
  if [[ "$2" == -o ]]; then shift 5; set -- -d "$@"; fi
  command install "$@"
}
default_hosts() { echo localhost; }
systemd-run() {
  awk -F= '$1 == "MCP_BIND" { bind=$2 } $1 == "MCP_PORT" { port=$2 } END { print bind; print port }' "$MCP_CONFIG/service.env"
}
systemctl() {
  case "$1" in
    daemon-reload) : ;;
    enable) touch "$FIXTURE/enabled" ;;
    restart)
      echo restart >> "$FIXTURE/restarts"
      rm -f "$FIXTURE/active"
      [[ "${FAULT:-}" != start ]] || return 76
      touch "$FIXTURE/active"
      ;;
    is-active) [[ -e "$FIXTURE/active" ]] ;;
    *) return 2 ;;
  esac
}
wait_for_service() {
  if [[ "${FRESH:-}" == 1 ]]; then [[ ! -e "$MCP_ROOT/.managed" ]] || return 78; fi
  systemctl is-active --quiet "$APP"
}
post_install_script() { :; }
'''

    def assert_complete(self, result, root):
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        for marker in ('.owner', '.managed'):
            self.assertEqual((root / 'app' / marker).read_text(), 'scripts-underground/proxmox-mcp\n')
        self.assertTrue((root / 'active').exists())
        self.assertFalse(list((root / 'app').glob('.download.*')))

    def test_interruption_at_root_rename(self):
        for point, sig in (('before', signal.SIGTERM), ('after', signal.SIGTERM),
                           ('after', signal.SIGHUP), ('after', signal.SIGINT)):
            with self.subTest(point=point, sig=sig), tempfile.TemporaryDirectory() as work:
                root = Path(work)
                result = self.run_fixture(work, self.converge_fixture() + r'''
mv() {
  if [[ "${*: -1}" != "$MCP_ROOT" ]]; then command mv "$@"; return; fi
  [[ "$POINT" != before ]] || kill -s "$FIXTURE_SIGNAL" "$BASHPID"
  command mv "$@"
  kill -s "$FIXTURE_SIGNAL" "$BASHPID"
}
download_payload() { echo unexpected-download; return 1; }
''', dispatch='', POINT=point, FIXTURE_SIGNAL=str(sig.value))
                self.assertEqual(result.returncode, 128 + sig.value, result.stdout + result.stderr)
                self.assertIn('spinner-stopped', result.stdout)
                self.assertNotIn('unexpected-download', result.stdout)
                self.assertFalse(list(root.glob('.proxmox-mcp.*')))
                self.assertEqual((root / 'app').exists(), point == 'after')
                self.assertEqual((root / 'app/.owner').exists(), point == 'after')
                self.assertFalse((root / 'app/.managed').exists())
                retry = self.run_fixture(work, self.converge_fixture(), dispatch='', menu_input='abort\n', FRESH='1')
                self.assert_complete(retry, root)
                self.assertEqual('Previous install did not finish; completing it.' in retry.stdout, point == 'after')
                self.assertNotIn('Installed celld version:', retry.stdout)

    def test_failed_download_resumes_without_menu(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            result = self.run_fixture(work, self.converge_fixture(), dispatch='', FAULT='download', var_mcp_bind='127.0.0.1')
            self.assertEqual(result.returncode, 74, result.stdout + result.stderr)
            self.assertIn('proxmox-mcp setup did not complete.', result.stderr)
            self.assertTrue((root / 'app/.owner').exists())
            self.assertFalse((root / 'app/.managed').exists())
            self.assertFalse(list((root / 'app').glob('.download.*')))
            retry = self.run_fixture(work, self.converge_fixture(), dispatch='', menu_input='abort\n', FRESH='1')
            self.assert_complete(retry, root)
            self.assertIn('Previous install did not finish; completing it.', retry.stdout)
            self.assertNotIn('Installed celld version:', retry.stdout)
            self.assertIn('MCP_BIND=127.0.0.1\n', (root / 'config/service.env').read_text())

    def test_failed_update_leaves_previous_payload_and_can_retry(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            commands = self.converge_fixture()
            self.assert_complete(self.run_fixture(work, commands, dispatch='', FRESH='1'), root)
            config = root / 'config/service.env'
            saved = config.read_text() + '# saved config\n'
            config.write_text(saved)
            failed = self.run_fixture(work, commands, dispatch='update', FAULT='start', GENERATION='second')
            self.assertEqual(failed.returncode, 76, failed.stdout + failed.stderr)
            self.assertIn('proxmox-mcp setup did not complete.', failed.stderr)
            self.assertIn(str(root / 'app/.previous'), failed.stderr)
            self.assertFalse((root / 'active').exists())
            self.assertFalse(list((root / 'app').glob('.download.*')))
            self.assertFalse((root / 'app/.managed').exists())
            for path in ('celld/celld', 'celld/version', 'app/worker.js', 'app/wrangler.json'):
                self.assertEqual((root / 'app' / path).read_text(), 'second\n')
                self.assertEqual((root / 'app/.previous' / path).read_text(), 'first\n')
            failed_again = self.run_fixture(work, commands, dispatch='', FAULT='start', GENERATION='second')
            self.assertEqual(failed_again.returncode, 76, failed_again.stdout + failed_again.stderr)
            self.assertEqual((root / 'app/.previous/celld/version').read_text(), 'first\n')
            retry = self.run_fixture(work, commands, dispatch='', GENERATION='second')
            self.assert_complete(retry, root)
            self.assertNotIn('Installed celld version:', retry.stdout)
            self.assertEqual((root / 'app/.previous/celld/version').read_text(), 'first\n')
            self.assertEqual(config.read_text(), saved)

    def test_update_validates_saved_config_before_service_changes(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            commands = self.converge_fixture()
            self.assert_complete(self.run_fixture(work, commands, dispatch='', FRESH='1'), root)
            (root / 'config/service.env').write_text('MCP_BIND=127.0.0.1\nMCP_PORT=broken\n')
            result = self.run_fixture(work, commands, dispatch='update', GENERATION='second')
            self.assertNotEqual(result.returncode, 0, result.stdout)
            self.assertIn('MCP port must be an integer', result.stderr)
            self.assertTrue((root / 'app/.managed').is_file())
            self.assertTrue((root / 'active').exists())
            self.assertEqual((root / 'restarts').read_text(), 'restart\n')
            self.assertEqual((root / 'app/celld/version').read_text(), 'first\n')

    def test_update_ignores_unused_environment_settings(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            commands = self.converge_fixture()
            self.assert_complete(self.run_fixture(work, commands, dispatch='', FRESH='1'), root)
            config = root / 'config/service.env'
            saved = config.read_text()
            result = self.run_fixture(work, commands, dispatch='update', var_mcp_port='invalid')
            self.assert_complete(result, root)
            self.assertEqual(config.read_text(), saved)

    def test_update_replaces_symlinked_unit_without_touching_its_target(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            commands = self.converge_fixture()
            self.assert_complete(self.run_fixture(work, commands, dispatch=''), root)
            unit = root / 'unit'
            original = unit.rename(root / 'external.service')
            original.write_text('external unit\n')
            original.chmod(0o600)
            unit.symlink_to(original)
            self.assert_complete(self.run_fixture(work, commands, dispatch='update'), root)
            self.assertEqual(original.read_text(), 'external unit\n')
            self.assertEqual(original.stat().st_mode & 0o777, 0o600)
            self.assertFalse(unit.is_symlink())
            self.assertTrue(unit.is_file())

    def test_update_and_retry_preserve_disabled_unit(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            commands = self.converge_fixture()
            self.assert_complete(self.run_fixture(work, commands, dispatch=''), root)
            (root / 'enabled').unlink()
            self.assert_complete(self.run_fixture(work, commands, dispatch='update'), root)
            self.assertFalse((root / 'enabled').exists())
            result = self.run_fixture(work, commands, dispatch='update', FAULT='start')
            self.assertEqual(result.returncode, 76, result.stdout + result.stderr)
            self.assert_complete(self.run_fixture(work, commands, dispatch=''), root)
            self.assertFalse((root / 'enabled').exists())

    def test_resume_refuses_foreign_account_and_uninstall_preserves_it(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            commands = self.converge_fixture()
            result = self.run_fixture(work, commands + '\ngroupadd() { return 73; }\n', dispatch='')
            self.assertEqual(result.returncode, 73, result.stdout + result.stderr)
            self.assertTrue((root / 'app/.owner').is_file())
            self.assertFalse((root / 'app/.account').exists())
            for path in ('user', 'group'):
                (root / path).write_text('foreign\n')
            retry = self.run_fixture(work, commands, dispatch='')
            with self.subTest(action='resume'):
                self.assertNotEqual(retry.returncode, 0, retry.stdout)
                self.assertIn('Refusing to adopt', retry.stderr)
            result = self.run_fixture(work, self.account_fixture() + '\nsystemctl() {\n'
                                      '  case "$1" in show) echo inactive ;; daemon-reload) : ;; *) return 2 ;; esac\n'
                                      '}\n', dispatch='uninstall')
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertFalse((root / 'app').exists())
            for path in ('user', 'group'):
                self.assertEqual((root / path).read_text(), 'foreign\n')

    def test_legacy_install_remains_installed_and_update_adds_owner(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            self.fixture_managed(work)
            commands = self.converge_fixture()
            result = self.run_fixture(work, commands, dispatch='', menu_input='abort\n')
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('Installed celld version:', result.stdout)
            self.assertIn('Aborted.', result.stdout)
            self.assertFalse((root / 'app/.owner').exists())
            self.assert_complete(self.run_fixture(work, commands, dispatch='', menu_input='update\n'), root)

    def test_fresh_precheck_refuses_foreign_resources(self):
        for path in ('app', 'state', 'unit', 'user', 'group'):
            with self.subTest(path=path), tempfile.TemporaryDirectory() as work:
                root = Path(work)
                foreign = root / path
                if path in ('app', 'state'):
                    foreign.mkdir()
                else:
                    foreign.touch()
                result = self.run_fixture(work, self.converge_fixture(), dispatch='')
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertIn('already exists', result.stderr)
                self.assertTrue(foreign.exists())
                self.assertFalse((root / 'app/.owner').exists())

    def account_fixture(self):
        return r'''
getent() {
  case "$1" in
    passwd) [[ -f "$FIXTURE/user" ]] || return 2 ;;
    group) [[ -f "$FIXTURE/group" ]] || return 2 ;;
  esac
}
useradd() { touch "$FIXTURE/user"; }
groupadd() { touch "$FIXTURE/group"; }
userdel() { [[ "${FAIL_USERDEL:-}" != 1 ]] && rm "$FIXTURE/user"; }
groupdel() { rm "$FIXTURE/group"; }
chown() { [[ -e "${@: -1}" ]]; }
'''

    def uninstall_fixture(self, work, state='legacy-partial'):
        root = Path(work)
        if state == 'legacy-partial':
            self.fixture_managed(work)
        else:
            (root / 'app').mkdir()
            (root / 'app/.owner').write_text('scripts-underground/proxmox-mcp\n')
        if state in ('legacy-partial', 'full'):
            for dirname in ('app/app', 'state', 'config', 'app/.previous'):
                (root / dirname).mkdir()
            for filename in ('app/app/worker.js', 'config/service.env', 'group'):
                (root / filename).touch()
        if state in ('user', 'full'):
            (root / 'user').touch()
            (root / 'app/.account').write_text('scripts-underground/proxmox-mcp\n')
        if state == 'full':
            (root / 'app/.managed').write_text('scripts-underground/proxmox-mcp\n')
            for path in ('unit', 'active'):
                (root / path).touch()
        return self.account_fixture() + r'''
systemctl() {
  local load_state=not-found active_state=inactive sub_state=dead
  printf '%s\n' "$*" >> "$FIXTURE/systemctl.log"
  if [[ -e "$MCP_UNIT" ]]; then load_state=loaded; fi
  if [[ -e "$FIXTURE/active" ]]; then active_state=active; sub_state=running; fi
  if [[ -e "$FIXTURE/failed" ]]; then active_state=failed; sub_state=failed; fi
  case "$1" in
    list-units) printf 'proxmox-mcp.service %s %s %s\n' "$load_state" "$active_state" "$sub_state" ;;
    show)
      [[ "${FAIL_SHOW:-}" != 1 ]] || return 1
      case "$*" in
        'show -p LoadState -p ActiveState --value proxmox-mcp.service') printf '%s\n' "$load_state" "$active_state" ;;
        'show -p ActiveState --value proxmox-mcp.service') printf '%s\n' "$active_state" ;;
        *) return 2 ;;
      esac
      ;;
    disable)
      [[ -e "$MCP_UNIT" ]] || return 1
      rm -f -- "$FIXTURE/active" "$FIXTURE"/*.wants/proxmox-mcp.service
      ;;
    stop)
      if [[ "$load_state" == not-found && "$active_state" == inactive ]]; then
        printf 'Failed to stop proxmox-mcp.service: Unit proxmox-mcp.service not loaded.\n' >&2
        return 5
      fi
      rm -f "$FIXTURE/active"
      if [[ "${FAIL_ON_STOP:-}" == 1 ]]; then touch "$FIXTURE/failed"; fi
      ;;
    daemon-reload) : ;;
    reset-failed)
      [[ "$2" == proxmox-mcp.service && "$active_state" == failed ]] || return 1
      case "${RESET_RC:-0}" in
        0 | 5) rm -f "$FIXTURE/failed" ;;
      esac
      return "${RESET_RC:-0}"
      ;;
    *) return 2 ;;
  esac
}
'''

    def test_uninstall_partial_or_full(self):
        for state in ('owner', 'user', 'full'):
            with self.subTest(state=state), tempfile.TemporaryDirectory() as work:
                root = Path(work)
                commands = self.uninstall_fixture(work, state)
                link = root / 'multi-user.target.wants/proxmox-mcp.service'
                if state == 'full':
                    link.parent.mkdir()
                    link.symlink_to(root / 'unit')
                result = self.run_fixture(work, commands, dispatch='uninstall')
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                for path in ('app', 'user', 'group', 'state', 'unit', 'active'):
                    self.assertFalse((root / path).exists(), path)
                self.assertEqual((root / 'config/service.env').exists(), state == 'full')
                self.assertFalse(os.path.lexists(link))
                log = (root / 'systemctl.log').read_text().splitlines()
                self.assertEqual('disable --now proxmox-mcp' in log, state == 'full')

    def test_uninstall_resumes_after_unit_and_user_removed(self):
        with tempfile.TemporaryDirectory() as work:
            commands = self.uninstall_fixture(work)
            root = Path(work)
            result = self.run_fixture(work, commands, dispatch='uninstall')
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            for path in ('app', 'state', 'unit', 'group', 'active', 'user', 'config/.dev.vars'):
                self.assertFalse((root / path).exists(), path)
            self.assertTrue((root / 'config/service.env').exists())

    def test_uninstall_with_removed_unit_file(self):
        for active in (False, True):
            with self.subTest(active=active), tempfile.TemporaryDirectory() as work:
                root = Path(work)
                commands = self.uninstall_fixture(work, 'full')
                prepare = '' if active else 'systemctl stop proxmox-mcp.service || exit $?\n'
                prepare += 'rm -- "$MCP_UNIT" && systemctl daemon-reload || exit $?\n'
                result = self.run_fixture(work, commands + prepare, dispatch='uninstall')
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertIn('Uninstalled proxmox-mcp', result.stdout)
                for path in ('app', 'state', 'unit', 'group', 'active', 'user'):
                    self.assertFalse((root / path).exists(), path)
                self.assertTrue((root / 'config/service.env').exists())
                repeat = self.run_fixture(work, commands, dispatch='uninstall')
                self.assertNotEqual(repeat.returncode, 0, repeat.stdout + repeat.stderr)
                self.assertIn('No managed proxmox-mcp installation found.', repeat.stderr)

    def test_uninstall_cleans_enablement_and_failed_state_with_missing_unit(self):
        for active in (False, True):
            with self.subTest(active=active), tempfile.TemporaryDirectory() as work:
                root = Path(work)
                commands = self.uninstall_fixture(work, 'full')
                links = {}
                for target, destination in (
                    ('multi-user', root / 'unit'),
                    ('another', root / 'unit'),
                    ('relative', '../proxmox-mcp.service'),
                    ('foreign', root / 'foreign.service'),
                    ('newline', str(root / 'unit') + '\n'),
                ):
                    link = root / f'{target}.target.wants/proxmox-mcp.service'
                    link.parent.mkdir()
                    link.symlink_to(destination)
                    links[link] = Path(destination)
                if not active:
                    (root / 'active').unlink()
                result = self.run_fixture(work, commands + 'rm -- "$MCP_UNIT"\nsystemctl daemon-reload\n',
                                          dispatch='uninstall', FAIL_ON_STOP='1')
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                log = (root / 'systemctl.log').read_text().splitlines()
                reset = 'reset-failed proxmox-mcp.service'
                with self.subTest(check='failed state'):
                    self.assertEqual(log.count(reset), int(active), log)
                    if active:
                        self.assertGreater(log.index(reset), log.index('daemon-reload', 1), log)
                    self.assertFalse((root / 'failed').exists())
                for link, destination in links.items():
                    with self.subTest(link=link.parent.name):
                        if destination in (root / 'unit', Path('../proxmox-mcp.service')):
                            self.assertFalse(os.path.lexists(link), f'leftover: {link}')
                        else:
                            self.assertEqual(link.readlink(), destination)
                self.assertFalse((root / 'app').exists())

    def test_uninstall_records_enablement_link_removal_failure(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            commands = self.uninstall_fixture(work)
            link = root / 'multi-user.target.wants/proxmox-mcp.service'
            link.parent.mkdir()
            link.symlink_to(root / 'unit')
            result = self.run_fixture(work, commands + r'''
rm() {
  [[ "${*: -1}" != "$FIXTURE/multi-user.target.wants/proxmox-mcp.service" ]] || return 1
  command rm "$@"
}
''', dispatch='uninstall')
            self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
            self.assertIn(f'Uninstall failed: remove {link}', result.stderr)
            self.assertTrue(link.is_symlink())
            self.assertTrue((root / 'app/.owner').is_file())

    def test_uninstall_reset_failed_records_only_unexpected_errors(self):
        for rc in (5, 42):
            with self.subTest(rc=rc), tempfile.TemporaryDirectory() as work:
                root = Path(work)
                commands = self.uninstall_fixture(work)
                (root / 'failed').touch()
                result = self.run_fixture(work, commands, dispatch='uninstall', RESET_RC=str(rc))
                self.assertEqual(result.returncode, int(rc != 5), result.stdout + result.stderr)
                self.assertIn('reset-failed proxmox-mcp.service', (root / 'systemctl.log').read_text())
                self.assertEqual((root / 'app/.owner').is_file(), rc != 5)
                if rc != 5:
                    self.assertIn('Uninstall failed: systemctl reset-failed', result.stderr)

    def test_uninstall_records_unit_state_query_failure(self):
        with tempfile.TemporaryDirectory() as work:
            commands = self.uninstall_fixture(work)
            result = self.run_fixture(work, commands, dispatch='uninstall', FAIL_SHOW='1')
            self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
            self.assertIn('Uninstall failed: systemctl show', result.stderr)
            self.assertTrue((Path(work) / 'app/.owner').is_file())

    def test_pending_uninstall_honors_abort_and_rejects_invalid_action(self):
        for action in ('abort', 'invalid'):
            with self.subTest(action=action), tempfile.TemporaryDirectory() as work:
                root = Path(work)
                commands = self.uninstall_fixture(work, 'full')
                marker = root / 'app/.uninstalling'
                marker.write_text('scripts-underground/proxmox-mcp\n')

                def snapshot():
                    return {path.relative_to(root): (path.stat().st_mode, path.read_bytes() if path.is_file() else None)
                            for path in root.rglob('*')}

                before = snapshot()
                result = self.run_fixture(work, commands, dispatch=action)
                if action == 'abort':
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertIn('Aborted.', result.stdout.splitlines())
                else:
                    self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                    self.assertIn('PROXMOX_MCP_ACTION must be update, uninstall or abort.', result.stderr)
                self.assertEqual(snapshot(), before)

    def test_uninstall_collects_userdel_failure_and_can_retry(self):
        with tempfile.TemporaryDirectory() as work:
            commands = self.uninstall_fixture(work)
            root = Path(work)
            for path in ('unit', 'user', 'active'):
                (root / path).touch()
            result = self.run_fixture(work, commands, dispatch='uninstall', FAIL_USERDEL='1')
            self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
            self.assertIn('userdel', result.stderr)
            self.assertNotIn('Uninstalled proxmox-mcp', result.stdout)
            with self.subTest(stage='pending uninstall'):
                self.assertTrue((root / 'app/.uninstalling').is_file())
                self.assertIn('Re-run the script to finish removing', result.stderr)
            for path in ('app/app', 'state', 'unit', 'group', 'active'):
                self.assertFalse((root / path).exists(), path)
            self.assertTrue((root / 'user').exists())
            self.assertFalse((root / 'app/.managed').exists())
            self.assertTrue((root / 'app/.owner').exists())
            retry = self.run_fixture(work, commands, dispatch='')
            self.assertEqual(retry.returncode, 0, retry.stdout + retry.stderr)
            self.assertFalse((root / 'app').exists())
            self.assertFalse((root / 'user').exists())

    def test_lifecycle_lock_is_taken_before_marker_lookup(self):
        with tempfile.TemporaryDirectory() as work, (Path(work) / 'lock').open('w') as lock:
            commands = '''
cat() { echo marker-read >&2; command cat "$@"; }
converge() { echo converge-started; }
uninstall_script() { echo uninstall-started; }
post_install_script() { :; }
'''
            fcntl.flock(lock, fcntl.LOCK_EX)
            blocked_install = self.run_fixture(work, commands, dispatch='')
            self.assertEqual(blocked_install.returncode, 75, blocked_install.stdout + blocked_install.stderr)
            self.assertNotIn('converge-started', blocked_install.stdout)
            self.fixture_managed(work)
            for action in ('update', 'uninstall'):
                with self.subTest(action=action):
                    result = self.run_fixture(work, commands, dispatch=action)
                    self.assertEqual(result.returncode, 75, result.stdout + result.stderr)
                    self.assertNotIn('marker-read', result.stderr)
                    self.assertNotIn('started', result.stdout)
            fcntl.flock(lock, fcntl.LOCK_UN)
            result = self.run_fixture(work, commands, dispatch='update')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('converge-started', result.stdout)

    def run_helper(self, helper, bind, allowed=''):
        script = (REPO / 'scripts/pve/proxmox-mcp.sh').read_text().split('\n# framework bootstrap\n', 1)[0]
        fixtures = '''
ip() {
  case "$2" in
    -4) printf '2: eth0 inet 192.0.2.1/24 scope global\n' ;;
    -6) printf '2: eth0 inet6 2001:db8::1/64 scope global\n' ;;
  esac
}
if [[ "$1" == client_host ]]; then
  MCP_BIND=$2
  MCP_PORT=9000
  case "$MCP_BIND" in
    0.0.0.0) MCP_PROBE_ADDRESS=127.0.0.1 ;;
    ::) MCP_PROBE_ADDRESS='[::1]' ;;
    *:*) MCP_PROBE_ADDRESS="[$MCP_BIND]" ;;
    *) MCP_PROBE_ADDRESS=$MCP_BIND ;;
  esac
  allowed=$3
  curl() {
    [[ "${@: -1}" == "http://$MCP_PROBE_ADDRESS:$MCP_PORT/" ]] || return 1
    [[ -z "$allowed" || "${@: -2:1}" == "Host: $allowed:$MCP_PORT" ]] || return 1
    printf '%s' 'proxmox-mcp: read-only LXC catalogue. POST /mcp (Streamable HTTP, JSON).'
  }
  select_mcp_host client
else
  "$1" "$2"
fi
'''
        return subprocess.run(['bash', '-c', script + fixtures, 'fixture', helper, bind, allowed],
                              capture_output=True, text=True, timeout=10)

    def test_canonical_bind_parses_literals_without_dns(self):
        for addr, canonical in [('127.0.0.42', '127.0.0.42'), ('0:0:0:0:0:0:0:1', '::1'),
                                ('localhost', None), ('fe80::1%eth0', None), ('[::1]', None)]:
            with self.subTest(addr=addr):
                result = self.run_helper('canonical_bind', addr)
                self.assertEqual(result.returncode, 1 if canonical is None else 0, result.stderr)
                self.assertEqual(result.stdout, canonical or '')

    def test_client_host_selects_global_address_only_for_wildcards(self):
        for bind, expected in [('127.0.0.42', '127.0.0.42'), ('192.0.2.42', '192.0.2.42'),
                               ('::1', '[::1]'), ('0.0.0.0', '192.0.2.1'), ('::', '[2001:db8::1]')]:
            with self.subTest(bind=bind):
                result = self.run_helper('client_host', bind)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.strip(), expected)

    def test_client_host_falls_back_only_to_an_accepted_local_address(self):
        for allowed, expected in [('[::1]', '[::1]'), ('localhost', 'localhost'), ('mcp.example', None)]:
            with self.subTest(allowed=allowed):
                result = self.run_helper('client_host', '::', allowed)
                self.assertEqual(result.returncode, 1 if expected is None else 0, result.stderr)
                self.assertEqual(result.stdout.strip(), expected or '')


class NativeInstallerTestCase(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # Gate the effecting class itself, including direct unittest selection.
        result = subprocess.run(
            [sys.executable, '-B', str(REPO / 'tests/lib/entrypoint.py'), 'proxmox-mcp'],
            timeout=40,
        )
        if result.returncode:
            raise SystemExit(result.returncode)
        if subprocess.run(['/usr/bin/systemd-detect-virt', '--vm', '--quiet'], timeout=10).returncode:
            print('CONTEXT_REFUSED: native installer fixtures require a VM', file=sys.stderr)
            raise SystemExit(65)
        if os.environ.get('SU_TEST_GUARD_ONLY') == '1':
            raise unittest.SkipTest('native installer admission only')


class InstallerAdmissionTest(NativeInstallerTestCase):
    def test_direct_entrypoint_requires_native_token(self):
        # Use the independently admitted native context and TMPDIR of this suite.
        argv = ['/bin/bash', str(REPO / 'tests/proxmox-mcp.test.sh')]
        env = dict(os.environ, SU_TEST_GUARD_ONLY='1')
        admitted = subprocess.run(argv, env=env, capture_output=True, text=True, timeout=60)
        self.assertEqual(admitted.returncode, 0, admitted.stderr)
        self.assertIn('ENTRYPOINT_ADMITTED proxmox-mcp native-unit', admitted.stdout)
        self.assertIn('Ran 0 tests', admitted.stderr)

        del env['L2_NATIVE_FIXTURES']
        refused = subprocess.run(argv, env=env, capture_output=True, text=True, timeout=60)
        self.assertEqual(refused.returncode, 65, refused.stderr)
        self.assertIn('CONTEXT_REFUSED: native systemd fixture token required', refused.stderr)


class InstallerTest(NativeInstallerTestCase):
    def server(self, handler, port=0):
        server = http.server.ThreadingHTTPServer(('127.0.0.1', port), handler)
        self.addCleanup(server.server_close)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.shutdown)
        self.assertNotIn(server.server_port, (8000, 9876))
        return server

    def prepare_install_fixture(self, workspace):
        # Register the close first: unittest runs cleanups in reverse order,
        # including when setUp fails. Never unlink a live lock inode.
        fd = os.open(workspace / '.proxmox-mcp-installer.lock', os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
        self.addCleanup(os.close, fd)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise RuntimeError('native installer fixture is busy') from error
        for path in (APP, STATE, CONF, UNIT, ENABLE):
            self.assertFalse(os.path.lexists(path), f'fixture would collide with {path}')
        for database in ('passwd', 'group'):
            self.assertEqual(subprocess.run(['getent', database, 'proxmox-mcp']).returncode, 2)
        self.assertTrue((REPO / '_site/agent/v1/manifest.json').is_file())
        work = self.enterContext(tempfile.TemporaryDirectory(prefix='mcp-installer-'))
        self.work = Path(work)
        self.addCleanup(self.clean_install)

    def setUp(self):
        # All admitted operation workspaces share this guest-wide workspace
        # root; a lock under a checkout or per-run TMPDIR would not serialize them.
        self.prepare_install_fixture(Path('/var/lib/scripts-underground/test-workflow-runs'))
        self.shim('pveversion', 'echo "fixture only, not Proxmox"\n')
        self.shim('systemctl', '''
printf '%s\n' "$*" >> "$FIXTURE/systemctl.log"
if [[ "${FAULT:-}" == start && "$1" == restart && "$2" == proxmox-mcp && ! -e "$FIXTURE/faulted" ]]; then
  touch "$FIXTURE/faulted"
  exit 76
fi
exec /usr/bin/systemctl "$@"
''')
        self.source = self.server(functools.partial(Source, directory=str(REPO)))
        self.source.mode = 'normal'
        self.source.reads = []
        self.source.files = {name: (REPO / DIST.strip('/') / name).read_bytes()
                             for name in ('worker.js', 'wrangler.json')}
        artifacts = self.server(functools.partial(Source, directory=str(REPO / '_site')))
        self.artifacts = f'http://127.0.0.1:{artifacts.server_port}'
        with socket.socket() as listener:
            listener.bind(('127.0.0.1', 0))
            self.port = listener.getsockname()[1]
        self.assertNotIn(self.port, (8000, 9876))
        self.url = f'http://127.0.0.1:{self.port}'

    def shim(self, name, commands):
        file = self.work / name
        file.write_text('#!/usr/bin/env bash\n' + commands)
        file.chmod(0o755)

    def clean_install(self):
        # Only armed after admission and proving every resource absent.
        if UNIT.exists() or ENABLE.is_symlink():
            subprocess.run(['systemctl', 'disable', '--now', 'proxmox-mcp'], check=True, capture_output=True)
            UNIT.unlink(missing_ok=True)
            subprocess.run(['systemctl', 'daemon-reload'], check=True)
        subprocess.run(['systemctl', 'reset-failed', 'proxmox-mcp'], capture_output=True)
        if subprocess.run(['getent', 'passwd', 'proxmox-mcp'], capture_output=True).returncode == 0:
            subprocess.run(['userdel', 'proxmox-mcp'], check=True)
        if subprocess.run(['getent', 'group', 'proxmox-mcp'], capture_output=True).returncode == 0:
            subprocess.run(['groupdel', 'proxmox-mcp'], check=True)
        for path in (APP, STATE, CONF):
            if path.exists():
                shutil.rmtree(path)

    def run_installer(self, action='', fault='', **settings):
        return subprocess.run(
            ['bash', str(REPO / 'scripts/pve/proxmox-mcp.sh')], stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=180,
            env=dict(os.environ, PATH=f'{self.work}:{os.environ["PATH"]}', FIXTURE=str(self.work),
                     FAULT=fault, PROXMOX_MCP_ACTION=action, TERM='dumb', VERBOSE='yes',
                     REPO_BASE=f'http://127.0.0.1:{self.source.server_port}',
                     **({'var_mcp_bind': '127.0.0.1', 'var_mcp_port': str(self.port),
                         'var_mcp_artifacts': self.artifacts} | settings)),
        )

    def ready(self):
        for _ in range(60):
            try:
                with urlopen(self.url, timeout=1) as response:
                    if response.read() == IDENTITY:
                        return
            except OSError:
                pass
            time.sleep(0.5)
        self.fail('installed endpoint did not serve the catalogue greeting')

    def install(self):
        run = self.run_installer()
        self.assertEqual(run.returncode, 0, run.stdout)
        self.assertIn('MCP URL:', run.stdout)
        self.ready()

    def assert_failed(self, run):
        self.assertNotEqual(run.returncode, 0, run.stdout)
        for success in ('Installed proxmox-mcp', 'Updated proxmox-mcp', 'MCP URL:', 'Claude Code:', 'OpenCode V2'):
            self.assertNotIn(success, run.stdout)

    def test_switch_between_bundle_reads_does_not_stop_service(self):
        self.install()
        self.source.mode = 'switch'
        self.source.reads.clear()
        log = self.work / 'systemctl.log'
        log.write_text('')
        run = self.run_installer('update')
        self.assertNotIn('stop proxmox-mcp', log.read_text(), run.stdout)
        self.assert_failed(run)
        self.assertEqual(self.source.reads.count('SHA256SUMS'), 1)
        self.assertEqual((APP / 'app/wrangler.json').read_bytes(), self.source.files['wrangler.json'])
        self.ready()

    def test_unrelated_listener_does_not_complete_install(self):
        self.server(functools.partial(Source, directory=str(self.work)), self.port)
        self.assert_failed(self.run_installer())
        self.assertTrue((APP / '.owner').is_file())
        self.assertFalse((APP / '.managed').exists())
        self.assertFalse(list(APP.glob('.download.*')))

    def test_failed_download_resumes_without_menu(self):
        CONF.mkdir(mode=0o700)
        config = CONF / 'service.env'
        saved = f'MCP_BIND=127.0.0.1\nMCP_PORT={self.port}\n# saved configuration\n'
        config.write_text(saved)
        self.source.mode = 'missing'
        self.assert_failed(self.run_installer())
        self.assertTrue((APP / '.owner').is_file())
        self.assertFalse((APP / '.managed').exists())
        self.assertEqual(config.read_text(), saved)
        self.source.mode = 'normal'
        resumed = self.run_installer()
        self.assertEqual(resumed.returncode, 0, resumed.stdout)
        self.assertIn('Previous install did not finish; completing it.', resumed.stdout)
        self.assertNotIn('Installed celld version:', resumed.stdout)
        self.assertTrue((APP / '.managed').is_file())
        self.ready()
        self.assertEqual(config.read_text(), saved)
        rerun = self.run_installer()
        self.assertEqual(rerun.returncode, 0, rerun.stdout)
        self.assertIn('Installed celld version:', rerun.stdout)
        self.assertIn('Aborted.', rerun.stdout)

    def assert_wildcard_lifecycle(self, bind, client_host, allowed):
        CONF.mkdir(mode=0o700)
        (CONF / 'service.env').write_text(f'MCP_BIND={bind}\nMCP_PORT={self.port}\n')
        config = CONF / '.dev.vars'
        saved = f'ARTIFACTS_BASE_URL={self.artifacts}\nexport ALLOWED_HOSTS = "{allowed}"\n'
        config.write_text(saved)
        url = f'http://{client_host}:{self.port}'
        for action in ('', 'update'):
            run = self.run_installer(action)
            self.assertEqual(run.returncode, 0, run.stdout)
            self.assertIn(f'MCP URL: {url}/mcp', run.stdout)
            self.assertEqual(config.read_text(), saved)
            with urlopen(url, timeout=2) as response:
                self.assertEqual(response.read(), IDENTITY)

    def test_wildcard_ipv4_with_lan_only_allowlist(self):
        addresses = subprocess.check_output(['ip', '-o', '-4', 'addr', 'show', 'scope', 'global'], text=True)
        lan = addresses.splitlines()[0].split()[3].split('/')[0]
        self.assert_wildcard_lifecycle('0.0.0.0', lan, lan)

    def test_wildcard_ipv6_uses_allowed_host_over_ipv6_loopback(self):
        self.shim('ip', '''
if [[ "$*" == '-o -6 addr show scope global' ]]; then
  printf '2: eth0 inet6 2001:db8::1/64 scope global\n'
  exit 0
fi
exec /usr/sbin/ip "$@"
''')
        self.assert_wildcard_lifecycle('::', '[::1]', '[::1],192.0.2.1')

    def test_wildcard_proxy_alias_does_not_print_unusable_client_commands(self):
        CONF.mkdir(mode=0o700)
        (CONF / 'service.env').write_text(f'MCP_BIND=0.0.0.0\nMCP_PORT={self.port}\n')
        (CONF / '.dev.vars').write_text(f'ARTIFACTS_BASE_URL={self.artifacts}\nALLOWED_HOSTS=mcp.example\n')
        run = self.run_installer()
        self.assertEqual(run.returncode, 0, run.stdout)
        self.assertIn('Use the configured endpoint for mcp.example.', run.stdout)
        for command in ('MCP URL:', 'Claude Code:', 'OpenCode V2'):
            self.assertNotIn(command, run.stdout)
        with urlopen(Request(self.url, headers={'Host': 'mcp.example'}), timeout=2) as response:
            self.assertEqual(response.read(), IDENTITY)

    def test_rejects_non_literal_binds_before_bundle_download(self):
        for bind in ('localhost', '127.000.0.1', '999.1.2.3', '1::2::3', '[::1]'):
            with self.subTest(bind=bind):
                run = self.run_installer(var_mcp_bind=bind)
                self.assert_failed(run)
                self.assertIn('Invalid MCP bind: use an IPv4 or IPv6 literal.', run.stdout)
                self.assertEqual(self.source.reads, [])

    def test_prints_ipv4_loopback_client_url(self):
        run = self.run_installer()
        self.assertEqual(run.returncode, 0, run.stdout)
        self.assertIn(f'MCP URL: {self.url}/mcp', run.stdout)
        self.assertIn('Remote clients need a proxy or tunnel', run.stdout)
        self.ready()

    def test_prints_saved_ipv6_loopback_client_url_after_update(self):
        for action in ('', 'update'):
            run = self.run_installer(action, var_mcp_bind='0:0:0:0:0:0:0:1' if not action else '0.0.0.0')
            self.assertEqual(run.returncode, 0, run.stdout)
            url = f'http://[::1]:{self.port}'
            self.assertIn(f'MCP URL: {url}/mcp', run.stdout)
            with urlopen(url, timeout=2) as response:
                self.assertEqual(response.read(), IDENTITY)

    def test_start_failure_keeps_previous_payload_and_can_retry(self):
        self.install()
        config = (CONF / 'service.env').read_bytes()
        old_worker = (APP / 'app/worker.js').read_bytes()
        self.source.files['worker.js'] += b'\n// candidate\n'
        failed = self.run_installer('update', fault='start', var_mcp_port='1')
        self.assert_failed(failed)
        self.assertTrue((self.work / 'faulted').exists())
        self.assertIn(str(APP / '.previous'), failed.stdout)
        self.assertEqual((APP / '.previous/app/worker.js').read_bytes(), old_worker)
        self.assertEqual((APP / 'app/worker.js').read_bytes(), self.source.files['worker.js'])
        retry = self.run_installer('update')
        self.assertEqual(retry.returncode, 0, retry.stdout)
        self.assertEqual((CONF / 'service.env').read_bytes(), config)
        self.ready()

    def test_lifecycle(self):
        # The integration compares the MCP with the website, not only with the artifacts.
        for page in ('scripts.json', 'lxc/cops/index.html'):
            self.assertTrue((REPO / '_site' / page).is_file(), f'_site/{page} is missing: build the whole website')
        self.install()
        for action in ('', 'update', 'uninstall', ''):
            with self.subTest(action=action):
                run = self.run_installer(action)
                self.assertEqual(run.returncode, 0, run.stdout)
                if action == 'uninstall':
                    self.assertFalse(APP.exists())
                    self.assertFalse(UNIT.exists())
                    self.assertTrue((CONF / 'service.env').exists())
                else:
                    self.ready()
                    run = subprocess.run(['node', 'services/mcp/test/integration.mjs', self.url + '/mcp'],
                                         cwd=REPO, env=dict(os.environ, ARTIFACTS_BASE_URL=self.artifacts),
                                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=120)
                    self.assertEqual(run.returncode, 0, run.stdout)


if __name__ == '__main__':
    unittest.main(verbosity=2)
