#!/usr/bin/env python3
"""The tables, downloads and evidence checks of tests/guest-suites, without a guest."""
from email.message import Message
import http.server
from importlib.machinery import SourceFileLoader
import io
import json
from pathlib import Path
import re
import socket
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
import unittest
from unittest.mock import patch
import urllib.error

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / 'tests/lib'), str(ROOT / 'tests/guest-suites')]
import context
import inputs
import preserve
import suites
from preservation_contract import validate_preservation_ack
from test_context import Resource
from test_pve import validate_native
from test_registry import REGISTRY, execution_policy

ci = SourceFileLoader('ci', str(ROOT / 'tests/ci')).load_module()
PLANNED = [item for group in suites.GROUPS.values() for item in group]


class Tables(unittest.TestCase):
    def test_every_registered_mode_runs_once_or_has_a_reason(self):
        run, _ = ci.fixtures()
        here = {(name, 'fixture') for name in run}
        registered = {(name, mode) for name, suite in REGISTRY.items() for mode in suite.modes}
        self.assertEqual(len(PLANNED), len(set(PLANNED)))
        self.assertEqual(set(PLANNED) & set(suites.NOT_RUN), set())
        self.assertEqual(here | set(PLANNED) | set(suites.NOT_RUN), registered)

    def test_ci_says_where_its_skipped_suites_run(self):
        _, skipped = ci.fixtures()
        self.assertTrue(skipped)
        self.assertIn('Not run anywhere: none', ci.not_run_report(skipped))
        self.assertIn('Not run anywhere: a-new-suite', ci.not_run_report([*skipped, 'a-new-suite']))

    def test_the_workflow_has_a_job_for_every_group(self):
        workflow = (ROOT / '.github/workflows/guest-suites.yml').read_text()
        groups = re.search(r'^ +group: \[(.*)\]$', workflow, re.M)[1].split(', ')
        self.assertEqual(groups, list(suites.GROUPS))

    def test_the_command_line(self):
        program = [sys.executable, '-B', str(ROOT / 'tests/guest-suites/suites.py')]
        listed = subprocess.run([*program, 'list', 'apps'], capture_output=True, text=True, check=True)
        self.assertEqual(listed.stdout, 'calibre-web-automated nested-install\nodysseus nested-install\n')
        self.assertNotEqual(subprocess.run([*program, 'list', 'unknown'], capture_output=True).returncode, 0)


class Containers(unittest.TestCase):
    def test_every_suite_that_makes_a_container_has_one(self):
        makers = {item for item in PLANNED if execution_policy(*item).public_phase in ('create', 'existing')}
        self.assertEqual(makers | {context.GLOBNOTES}, set(context.CONTAINERS))
        self.assertEqual(len({row[0] for row in context.CONTAINERS.values()}), len(context.CONTAINERS))

    def test_the_drawn_containers_pass_the_checks_of_tests_run(self):
        archive = dict(template='debian-13-standard_13.1-2_amd64.tar.zst', template_sha256='0' * 64)
        tags = set()
        for (suite, mode), sizes in context.CONTAINERS.items():
            with self.subTest(suite=suite, mode=mode):
                runs, _ = context.scratch(suite, mode)
                made = context.draw_container(*sizes, str(runs / 'creation.json'), '10.0.2.10', archive)
                validate_native(made['native'], dict(nested=[made['nested']], runs=str(runs)))
                tags.add(Resource(**made['nested']).tag)
        self.assertEqual(len(tags), len(context.CONTAINERS))

    def test_the_pool_holds_every_container_of_a_group(self):
        script = (ROOT / 'tests/guest-suites/guest.sh').read_text()
        pool = int(re.search(r'--type thin-pool -L (\d+)G', script)[1])
        other = int(re.search(r'--type thin -V (\d+)G', script)[1])
        for group, items in suites.GROUPS.items():
            with self.subTest(group=group):
                # tests/run wants 2 GiB left after the last one.
                needed = sum(context.CONTAINERS[item][3] for item in items if item in context.CONTAINERS)
                self.assertGreaterEqual(pool, needed + other + 2)

    def test_tests_run_makes_the_directory_of_the_history_in_a_container(self):
        self.assertIn(context.HISTORY.parent, context.SOURCE.parents)
        self.assertFalse(context.HISTORY.is_relative_to(context.SOURCE))

    def test_a_missing_input_is_named(self):
        value = dict(path='/key.gpg', sha256='0' * 64)
        delivered = {'maintenance-gpg-key': {'gpg_fixture': value, 'unrelated': value}}
        self.assertEqual(context.parameters('maintenance-gpg-key', 'fixture', delivered), {'gpg_fixture': value})
        self.assertEqual(context.parameters('codeberg-release', 'live', {}), {})
        with self.assertRaisesRegex(SystemExit, 'gpg_fixture for maintenance-gpg-key'):
            context.parameters('maintenance-gpg-key', 'fixture', {})


class GuestScript(unittest.TestCase):
    @staticmethod
    def call(*arguments):
        return subprocess.run(['bash', str(ROOT / 'tests/guest-suites/guest.sh'), *arguments],
                              capture_output=True, text=True, timeout=120)

    def test_python_leaves_no_caches_in_the_admitted_source(self):
        with tempfile.TemporaryDirectory() as work:
            (Path(work) / 'imported.py').write_text('')
            result = self.call('python3', '-c', 'import sys; sys.path.insert(0, sys.argv[1]); import imported', work)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual([path.name for path in Path(work).iterdir()], ['imported.py'])

    def test_a_server_that_starts_late_is_waited_for(self):
        with socket.socket() as probe:
            probe.bind(('127.0.0.1', 0))
            port = probe.getsockname()[1]
        servers = []

        def start():
            servers.append(http.server.HTTPServer(('127.0.0.1', port), http.server.SimpleHTTPRequestHandler))
            servers[0].serve_forever()

        late = threading.Timer(1.5, start)
        late.start()
        result = self.call('wait_for_url', f'http://127.0.0.1:{port}/')
        servers[0].shutdown()
        late.join()
        servers[0].server_close()
        self.assertEqual((result.returncode, result.stdout), (0, ''))


class Failures(unittest.TestCase):
    def setUp(self):
        self.work = Path(self.enterContext(tempfile.TemporaryDirectory()))

    def test_the_report_has_the_error_the_commands_and_the_end_of_the_log(self):
        run = self.work / 'suite-mode-0123'
        run.mkdir()
        (self.work / 'tmp').mkdir()
        records = {
            '1-native-result': dict(tool='pct', argv=['exec', '2010', '--', 'ping'], status=1, stdout='', stderr='first failure'),
            '2-native-result': dict(tool='lxc-attach', argv=['-n', '2010'], status=1, stdout='progress\rNo internet', stderr=''),
            '3-native-result': dict(tool='pct', argv=['exec', '2010', '--', 'cat', 'flag'], status=1, stdout='', stderr=''),
            '4-native-result': dict(tool='pct', argv=['stop', '2010'], status=0, stdout='stopped well', stderr=''),
            '5-app-failure': dict(error='framework install failed', status=1),
        }
        for name, data in records.items():
            (run / f'{name}.json').write_text(json.dumps(data))
        (run / 'install.log').write_text('old line\n' * 100 + '\x1b[31mInstallation failed\x1b[m\n')
        report = context.failure_report(self.work)
        for expected in ('app-failure: framework install failed', 'lxc-attach -n 2010', 'No internet', 'End of install.log:', '\nInstallation failed'):
            self.assertIn(expected, report)
        for unwanted in ('first failure', 'stopped well', '\x1b'):
            self.assertNotIn(unwanted, report)
        self.assertLess(report.count('old line'), 100)

    def test_a_suite_that_never_started_is_reported_too(self):
        self.assertEqual(context.failure_report(self.work), 'It recorded no run.')


class Downloads(unittest.TestCase):
    def setUp(self):
        self.work = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.waits = []
        self.enterContext(patch.object(inputs.time, 'sleep', self.waits.append))

    @staticmethod
    def busy(retry_after=None):
        headers = Message()
        if retry_after:
            headers['Retry-After'] = retry_after
        return urllib.error.HTTPError('https://host.invalid/file', 503, 'Backend.max_conn reached', headers, None)

    def test_a_busy_server_gets_longer_pauses_and_the_one_it_asks_for(self):
        answers = [self.busy(), self.busy('45'), self.busy(), io.BytesIO(b'data')]
        with patch.object(inputs.urllib.request, 'urlopen', side_effect=answers):
            inputs.download('https://host.invalid/file', self.work / 'file', inputs.sha(b'data'))
        self.assertEqual((self.work / 'file').read_bytes(), b'data')
        self.assertEqual(self.waits, [5, 45, 20])

    def test_a_date_or_nonsense_in_retry_after(self):
        self.assertEqual(inputs.retry_wait(1, self.busy('Wed, 21 Oct 2015 07:28:00 GMT')), 5)
        self.assertEqual(inputs.retry_wait(1, self.busy('soon')), 5)
        self.assertEqual(inputs.retry_wait(1, self.busy('Fri, 31 Dec 2100 23:59:59 GMT')), inputs.LONGEST_WAIT)

    def test_a_wrong_file_never_reaches_the_target(self):
        with patch.object(inputs.urllib.request, 'urlopen', side_effect=lambda *_, **__: io.BytesIO(b'other')):
            with self.assertRaisesRegex(SystemExit, 'pinned is'):
                inputs.download('https://host.invalid/file', self.work / 'file', inputs.sha(b'data'))
        self.assertFalse((self.work / 'file').exists())

    def test_one_host_never_gets_more_than_its_share(self):
        lock, running, seen = threading.Lock(), {}, {}
        both = threading.Barrier(inputs.PER_HOST)

        def fetch(url, *_):
            host = url.split('/')[2]
            with lock:
                running[host] = running.get(host, 0) + 1
                seen[host] = max(seen.get(host, 0), running[host])
            both.wait(timeout=30)
            with lock:
                running[host] -= 1

        with patch.object(inputs, 'download', fetch):
            inputs.download_all((f'https://one.invalid/{number}', None, None) for number in range(6))
        self.assertEqual(seen, {'one.invalid': inputs.PER_HOST})


# Does what the real programs do to the tree, as far as their settings ask for it.
FAKE_NODE = """#!/bin/bash
set -e
case "${1##*/} $2" in
  'npm-cli.js ci')
    mkdir -p node_modules/{express,typescript/bin,.bin}
    touch node_modules/express/index.js node_modules/typescript/bin/tsc
    if [[ $npm_config_bin_links == false ]]; then rmdir node_modules/.bin
    else ln -s ../typescript/bin/tsc node_modules/.bin/tsc; fi ;;
  'tsc ') [[ -f $1 && ! -e src/broken.ts ]]; mkdir build; cp src/main.ts build/main.js ;;
  'npm-cli.js prune') [[ $3 == --omit=dev ]]; rm -r node_modules/typescript ;;
  *) exit 64 ;;
esac
"""


class TubeArchivist(unittest.TestCase):
    def setUp(self):
        self.work = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.root = self.work / 'tree'
        self.source = self.root / 'opt/ta-bgutil/server/src'
        self.source.mkdir(parents=True)
        (self.source / 'main.ts').write_text('server')
        self.node = self.work / 'node'
        self.node.write_text(FAKE_NODE)
        self.node.chmod(0o755)

    def build(self):
        package = self.work / 'package'
        for name, text in (('DEBIAN/control', 'Package: nginx\nVersion: 1\nArchitecture: all\n'
                            'Maintainer: test <test@host.invalid>\nDescription: test\n'),
                           ('usr/sbin/nginx', 'nginx'), ('usr/share/doc/nginx/copyright', 'text')):
            (package / name).parent.mkdir(parents=True, exist_ok=True)
            (package / name).write_text(text)
        (package / 'usr/sbin/nginx').chmod(0o755)
        subprocess.run(['dpkg-deb', '--root-owner-group', '--build', package, self.work / 'nginx.deb'],
                       check=True, stdout=subprocess.DEVNULL)
        inputs.tubearchivist_fixtures(self.work / 'nginx.deb', self.node, self.work / 'npm-cli.js', self.root, self.work)

    def test_the_tree_has_the_programs_and_nothing_an_input_may_not_have(self):
        self.build()
        server = 'opt/ta-bgutil/server/'
        rows = {row['path']: row for row in inputs.source_files(self.root)}
        self.assertEqual(sorted(rows), ['nginx', server + 'build/main.js', server + 'node_modules/express/index.js',
                                        server + 'src/main.ts', 'usr/bin/node'])
        self.assertEqual({row['kind'] for row in rows.values()}, {'file'})
        self.assertEqual((self.root / 'nginx').read_text(), 'nginx')
        self.assertEqual([rows[name]['mode'] for name in ('nginx', 'usr/bin/node')], [0o755, 0o755])

    def test_a_failed_build_is_not_delivered(self):
        (self.source / 'broken.ts').write_text('')
        with self.assertRaises(subprocess.CalledProcessError):
            self.build()


class Evidence(unittest.TestCase):
    def setUp(self):
        self.work = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.log = self.work / 'install.log'
        self.log.write_bytes(b'installed\n')
        self.pending = self.work / 'preservation-pending.json'
        self.archive = self.work / 'evidence.tar'

    def fact(self, path):
        data = path.read_bytes()
        return dict(path=str(path), bytes=len(data), sha256=preserve.sha(data))

    def pack(self, created_ns):
        """The archive that context.py sends: the receipt, then what it lists."""
        self.pending.write_text(json.dumps(dict(schema=1, created_ns=created_ns, binding={}, evidence=[self.fact(self.log)])))
        with tarfile.open(self.archive, 'w') as archive:
            for path in (self.pending, self.log):
                archive.add(path, arcname=str(path).lstrip('/'))

    def test_the_guest_accepts_the_acknowledgement_of_a_true_copy(self):
        self.pack(time.time_ns())
        answer = json.loads(json.dumps(preserve.acknowledge(self.archive)))
        pending = json.loads(self.pending.read_text())
        self.assertEqual(validate_preservation_ack(answer, pending, self.fact(self.pending), time.time_ns()), answer)
        self.assertEqual(answer['external_manifest']['archive_sha256'], preserve.sha(self.archive.read_bytes()))

    def test_a_guest_clock_slightly_ahead_is_waited_for(self):
        ahead = time.time_ns() + 200 * 10 ** 6
        self.pack(ahead)
        self.assertGreaterEqual(preserve.acknowledge(self.archive)['external_manifest']['copied_at_ns'], ahead)

    def test_a_changed_or_missing_file_is_not_acknowledged(self):
        self.pack(time.time_ns())
        self.log.write_bytes(b'something else\n')
        with tarfile.open(self.archive, 'w') as archive:
            archive.add(self.pending, arcname=str(self.pending).lstrip('/'))
            archive.add(self.log, arcname=str(self.log).lstrip('/'))
        with self.assertRaisesRegex(SystemExit, 'differs'):
            preserve.acknowledge(self.archive)
        with tarfile.open(self.archive, 'w') as archive:
            archive.add(self.pending, arcname=str(self.pending).lstrip('/'))
        with self.assertRaisesRegex(SystemExit, 'differs'):
            preserve.acknowledge(self.archive)


if __name__ == '__main__':
    unittest.main(verbosity=2)
