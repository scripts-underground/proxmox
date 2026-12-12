#!/usr/bin/env bash
# Source core in a fresh shell for each trap case, without PVE or spinner setup.
set -euo pipefail
ROOT=$(realpath "$(dirname "${BASH_SOURCE[0]}")/..")
exec python3 -B - "$ROOT/misc/core.func" << 'PY'
import os
from pathlib import Path
import selectors
import signal
import subprocess
import sys
import unittest

CORE = Path(sys.argv.pop()).resolve(strict=True)
PAYLOAD = r'''
source "$1" || exit 99
stop_spinner() {
  printf 'stop-spinner\n'
  waiting=0
}
if [[ $2 == normal ]]; then
  exit 0
fi
if [[ $2 == custom ]]; then
  trap 'printf "custom-int\n"; waiting=0' INT
fi
waiting=1
printf 'ready\n'
while [[ $waiting == 1 ]]; do
  sleep 0.05
done
printf 'after-loop\n'
'''


class CoreSignalTraps(unittest.TestCase):
    def run_shell(self, mode, sig=None):
        # A fresh process avoids Bash's ignored SIGINT for asynchronous jobs.
        # Readiness is published only after sourcing core and installing any override.
        with subprocess.Popen(
            ['/bin/bash', '-c', PAYLOAD, 'core-signal-test', str(CORE), mode],
            env={'PATH': '/usr/bin:/bin', 'LC_ALL': 'C'},
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            start_new_session=True, text=True,
        ) as child:
            try:
                if sig is not None:
                    with selectors.DefaultSelector() as ready:
                        ready.register(child.stdout, selectors.EVENT_READ)
                        self.assertTrue(ready.select(timeout=5), 'shell did not announce readiness')
                    self.assertEqual(child.stdout.readline(), 'ready\n')
                    child.send_signal(sig)
                output, _ = child.communicate(timeout=5)
                return child.returncode, output.splitlines()
            finally:
                if child.returncode is None:
                    os.killpg(child.pid, signal.SIGKILL)
                    child.wait()

    def assert_signal_exit(self, sig, status):
        result = self.run_shell('default', sig)
        self.assertEqual(result, (status, ['stop-spinner', 'stop-spinner']))

    def test_interrupt_exits_before_following_code(self):
        self.assert_signal_exit(signal.SIGINT, 130)

    def test_terminate_exits_before_following_code(self):
        self.assert_signal_exit(signal.SIGTERM, 143)

    def test_normal_exit_stops_spinner(self):
        self.assertEqual(self.run_shell('normal'), (0, ['stop-spinner']))

    def test_caller_interrupt_handler_can_continue(self):
        self.assertEqual(self.run_shell('custom', signal.SIGINT),
                         (0, ['custom-int', 'after-loop', 'stop-spinner']))


unittest.main(verbosity=2)
PY
