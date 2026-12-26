#!/usr/bin/env python3
"""The tables and the evidence check of tests/guest-suites, without a guest."""
from importlib.machinery import SourceFileLoader
import json
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import tempfile
import time
import unittest

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / 'tests/lib'), str(ROOT / 'tests/guest-suites')]
import context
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

    def test_a_missing_input_is_named(self):
        value = dict(path='/key.gpg', sha256='0' * 64)
        delivered = {'maintenance-gpg-key': {'gpg_fixture': value, 'unrelated': value}}
        self.assertEqual(context.parameters('maintenance-gpg-key', 'fixture', delivered), {'gpg_fixture': value})
        self.assertEqual(context.parameters('codeberg-release', 'live', {}), {})
        with self.assertRaisesRegex(SystemExit, 'gpg_fixture for maintenance-gpg-key'):
            context.parameters('maintenance-gpg-key', 'fixture', {})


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
