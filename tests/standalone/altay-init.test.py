#!/usr/bin/env python3
"""Altay's post-update reboot acceptance requires a new native init instance."""
import importlib.util
import io
import json
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import call, patch

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("altay_install", ROOT / "tests/installs/altay.py")
altay = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(altay)


def stat_record(pid=1, command="systemd", ticks="12345"):
    # Fields3..21 precede the field22 starttime; native records have more fields.
    return f"{pid} ({command}) S " + " ".join(["0"] * 18 + [ticks] + ["0"] * 30) + "\n"


class InitIdentity(unittest.TestCase):
    def test_native_stat_and_namespace(self):
        self.assertEqual(altay.parse_init_identity(stat_record(), "pid:[4026532001]\n"),
                         (4026532001, 12345))

    def test_command_spaces_and_parentheses(self):
        for command in ("init with spaces", "init ) child", "(init) ) with spaces"):
            with self.subTest(command=command):
                self.assertEqual(altay.parse_init_identity(stat_record(command=command), "pid:[17]"),
                                 (17, 12345))

    def test_missing_malformed_wrong_pid_and_truncated_stat(self):
        for record in (None, "", "garbage", stat_record(pid=2), stat_record().replace("(", "", 1),
                       stat_record().replace(") ", " ", 1), "1 (init) S 0",
                       stat_record(ticks="0"), stat_record(ticks="-1"), stat_record(ticks="bad"),
                       stat_record().replace(") S ", ") bad ", 1)):
            with self.subTest(record=record):
                with self.assertRaises(AssertionError):
                    altay.parse_init_identity(record, "pid:[17]")

    def test_missing_malformed_and_nonpositive_namespace(self):
        for namespace in (None, "", "pid:17", "pid:[0]", "pid:[-1]", "pid:[bad]",
                          "mnt:[17]", "pid:[17] trailing"):
            with self.subTest(namespace=namespace):
                with self.assertRaises(AssertionError):
                    altay.parse_init_identity(stat_record(), namespace)

    def test_unchanged_init_fails(self):
        with self.assertRaisesRegex(AssertionError, "new PID1 instance"):
            altay.require_new_init([17, 12345], (17, 12345))

    def test_changed_native_pair_passes(self):
        for observed in ((18, 12345), (17, 12346), (18, 12346)):
            with self.subTest(observed=observed):
                altay.require_new_init([17, 12345], observed)

    def test_missing_and_invalid_saved_or_observed_pairs_fail(self):
        for invalid in (None, [], [17], [17, 1, 2], ["17", 1], [17, 0], [True, 1], "17:12345"):
            for previous, observed in ((invalid, (17, 1)), ((17, 1), invalid)):
                with self.subTest(previous=previous, observed=observed):
                    with self.assertRaises(AssertionError):
                        altay.require_new_init(previous, observed)

    def test_observer_uses_native_pid1_records(self):
        with patch.object(altay, "guest", side_effect=[
            SimpleNamespace(stdout=stat_record()), SimpleNamespace(stdout="pid:[17]\n"),
        ]) as guest:
            self.assertEqual(altay.init_identity("100"), (17, 12345))
        self.assertEqual(guest.call_args_list, [
            call("100", "cat", "/proc/1/stat"), call("100", "readlink", "/proc/1/ns/pid"),
        ])

    def test_capture_follows_manual_update_and_consumers(self):
        with tempfile.TemporaryDirectory() as directory:
            state = Path(directory)
            path = state / "fixture.json"
            path.write_text("{}")
            with patch.object(altay, "refuse_drift"), \
                    patch.object(altay, "manual_update") as update, \
                    patch.object(altay, "init_identity", return_value=(17, 12345)) as identity:
                order = unittest.mock.Mock()
                order.attach_mock(update, "update")
                order.attach_mock(identity, "identity")
                altay.maintenance("http://fixture", state, "100")
                self.assertEqual([item[0] for item in order.mock_calls], ["update", "identity"])
            self.assertEqual(json.loads(path.read_text())["init_before_reboot"], [17, 12345])

    def test_post_reboot_consumers_require_changed_init(self):
        with tempfile.TemporaryDirectory() as directory:
            state = Path(directory)
            (state / "fixture.json").write_text(json.dumps({"init_before_reboot": [17, 12345]}))
            with patch.object(altay, "init_identity", return_value=(17, 12345)), \
                    patch.object(altay, "kept") as kept:
                with self.assertRaises(AssertionError):
                    altay.rebooted("http://fixture", state, "100")
                kept.assert_not_called()
            with patch.object(altay, "init_identity", return_value=(18, 12346)), \
                    patch.object(altay, "kept") as kept, \
                    patch("sys.stdout", new_callable=io.StringIO):
                altay.rebooted("http://fixture", state, "100")
                kept.assert_called_once_with("http://fixture", state, "100")


if __name__ == "__main__":
    unittest.main()
