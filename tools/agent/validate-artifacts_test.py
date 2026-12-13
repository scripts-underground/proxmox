#!/usr/bin/env python3
"""Regression checks using a generated site. Run beside validate-artifacts.py in the test guest."""
import hashlib
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import sys
import tempfile
import unittest


class PublicationTest(unittest.TestCase):
    def test_publication_fixture_parity(self):
        contract_dir = Path(__file__).with_name("contract")
        contract = json.loads((contract_dir / "publication.json").read_text())
        fixture = json.loads((contract_dir / "publication-fixture.json").read_text())
        expected_paths = runpy.run_path(str(Path(__file__).with_name("validate-artifacts.py")))["expected_paths"]
        self.assertEqual(set(fixture["expected"]), expected_paths(contract, fixture["slugs"], fixture["sections_by_slug"]))


class InventoryTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.site = Path(temporary.name)
        base = self.site / "agent/v1"
        shutil.copytree(SITE / "agent/v1", base)
        self.manifest_path = base / "manifest.json"
        self.manifest = json.loads(self.manifest_path.read_text())
        self.prefix = f"agent/v1/{self.manifest['revision']}/"

    def validate(self, *, optimize=False):
        return subprocess.run(
            [sys.executable, str(Path(__file__).with_name("validate-artifacts.py")), str(self.site)],
            text=True, capture_output=True, check=False,
            env=dict(os.environ, PYTHONOPTIMIZE="1" if optimize else ""), timeout=30,
        )

    def test_valid_output(self):
        for optimize in (False, True):
            with self.subTest(optimize=optimize):
                result = self.validate(optimize=optimize)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("PASS:", result.stdout)

    def test_deployment_section_total_matches_published_items(self):
        path = self.prefix + "scripts/lxc/cops.json"
        detail = json.loads((self.site / path).read_text())
        descriptor = detail["deployment"]["sections"]["effects"]
        section_path = descriptor["artifact_path"]
        section = json.loads((self.site / (self.prefix + section_path)).read_text())
        actual = len(section["items"])
        descriptor["total"] = actual + 1
        data = json.dumps(detail).encode()
        (self.site / path).write_bytes(data)
        next(row for row in self.manifest["artifacts"] if row["path"] == path)["sha256"] = hashlib.sha256(data).hexdigest()
        self.manifest_path.write_text(json.dumps(self.manifest))

        for optimize in (False, True):
            with self.subTest(optimize=optimize):
                result = self.validate(optimize=optimize)
                self.assertEqual(result.returncode, 1, result.stdout)
                self.assertIn(f"deployment section total mismatch: {section_path}", result.stderr)
                self.assertIn(f"descriptor has {actual + 1}, section has {actual}", result.stderr)
                self.assertNotIn("PASS:", result.stdout)

    def test_optimized_validator_rejects_modified_source(self):
        path = self.site / (self.prefix + "source/lxc/cops.sh")
        with path.open("ab") as source:
            source.write(b"\n# changed after publication\n")
        result = self.validate(optimize=True)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn(f"SHA256 mismatch: {path}", result.stderr)
        self.assertNotIn("PASS:", result.stdout)

    def test_optimized_validator_rejects_mismatched_schema_alias(self):
        path = self.site / "agent/v1/schema/index.json"
        schema = json.loads(path.read_text())
        schema["description"] = "Modified alias, still a valid schema"
        path.write_text(json.dumps(schema))
        result = self.validate(optimize=True)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn("schema alias mismatch:", result.stderr)
        self.assertIn(self.prefix + "schema/index.json", result.stderr)
        self.assertNotIn("PASS:", result.stdout)

    def test_missing_records_and_files_by_kind(self):
        inventory = self.manifest["artifacts"][:]
        self.assertTrue(any("/verification.json" in row["path"] for row in inventory))
        for suffix in ("index.json", "tags.json", "framework/lxc.json", "schema/index.json",
                       "scripts/lxc/cops.json", "source/lxc/cops.sh", "deployment/lxc/cops/effects.json",
                       "deployment/lxc/globnotes/verification.json"):
            with self.subTest(suffix=suffix):
                path = self.prefix + suffix
                self.manifest["artifacts"] = [row for row in inventory if row["path"] != path]
                self.assertEqual(len(self.manifest["artifacts"]), len(inventory) - 1)
                self.manifest_path.write_text(json.dumps(self.manifest))
                file = self.site / path
                backup = file.with_suffix(".bak")
                file.rename(backup)
                try:
                    result = self.validate()
                    self.assertNotEqual(result.returncode, 0, result.stdout)
                    self.assertIn(suffix, result.stderr)
                    self.assertNotIn("PASS:", result.stdout)
                finally:
                    backup.rename(file)

    def test_listed_index_file_must_exist(self):
        (self.site / (self.prefix + "index.json")).unlink()
        result = self.validate()
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn("index.json", result.stderr)

    def test_unknown_artifact_records(self):
        inventory = self.manifest["artifacts"][:]
        cases = (
            ("scripts/lxc/cops.json", "scripts/lxc/fixture.txt"),
            ("source/lxc/cops.sh", "source/lxc/unindexed-fixture.sh"),
            ("deployment/lxc/cops/effects.json", "deployment/lxc/cops/unknown.json"),
            ("deployment/lxc/globnotes/verification.json", "deployment/lxc/cops/verification.json"),
            ("scripts/lxc/cops.json", "scripts/lxc/unindexed-fixture.json"),
        )
        for original, extra in cases:
            source, target = (self.site / (self.prefix + path) for path in (original, extra))
            self.assertFalse(target.exists())
            target.write_bytes(source.read_bytes())
            self.manifest["artifacts"] = inventory + [{
                "path": self.prefix + extra, "sha256": hashlib.sha256(target.read_bytes()).hexdigest(),
            }]
            self.manifest_path.write_text(json.dumps(self.manifest))
            for optimize in (False, True):
                with self.subTest(extra=extra, optimize=optimize):
                    result = self.validate(optimize=optimize)
                    self.assertEqual(result.returncode, 1, result.stdout)
                    self.assertIn(f"unknown artifact records: {extra}", result.stderr)
                    self.assertNotIn("PASS:", result.stdout)
            target.unlink()


if __name__ == "__main__":
    SITE = Path(sys.argv.pop(1))
    unittest.main()
