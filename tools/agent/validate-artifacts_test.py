#!/usr/bin/env python3
"""Regression checks using a generated site. Run beside validate-artifacts.py in the test guest."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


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

    def validate(self):
        return subprocess.run(
            [sys.executable, str(Path(__file__).with_name("validate-artifacts.py")), str(self.site)],
            text=True, capture_output=True, check=False,
        )

    def test_valid_output(self):
        result = self.validate()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("PASS:", result.stdout)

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


if __name__ == "__main__":
    SITE = Path(sys.argv.pop(1))
    unittest.main()
