"""Logs in as root on the serial console of a VM and prints what a command prints there.

    serial-login.py <socket> <password> <command> <seconds> <log>
"""
import re
import socket
import sys
import time

LOGIN = r'\S+ login: '
PROMPT = r'root@\S+(?::| )~\]?# '


class Console:
    def __init__(self, path, seconds, log):
        self.deadline = time.monotonic() + seconds
        self.log = open(log, 'ab', buffering=0)
        self.socket = socket.socket(socket.AF_UNIX)
        self.socket.connect(path)
        self.socket.settimeout(1)

    def send(self, line):
        self.socket.sendall(line.encode() + b'\r')

    def expect(self, pattern, seconds):
        """The first match in what arrives from now on, or None."""
        text = ''
        end = min(self.deadline, time.monotonic() + seconds)
        while time.monotonic() < end:
            try:
                data = self.socket.recv(4096)
            except TimeoutError:
                continue
            if not data:
                raise SystemExit('The VM closed its serial console')
            self.log.write(data)
            text += data.decode(errors='replace')
            if match := re.search(pattern, text):
                return match
        return None


def run(console, password, command):
    while time.monotonic() < console.deadline:
        found = console.expect(f'({LOGIN})|{PROMPT}', 60)
        if not found:
            # The prompt can be older than this connection. Enter shows a new one.
            console.send('')
            continue
        if found[1]:
            console.send('root')
            if not console.expect('[Pp]assword: ', 60):
                continue
            console.send(password)
            if not console.expect(PROMPT, 90):
                continue
        # The console repeats the typed line; the "$" in it keeps that from matching.
        console.send(f'echo "answer:<$({command})>"')
        if answer := console.expect(r'answer:<([^$<>]+)>', 60):
            return answer[1].replace('\r', '')
    raise SystemExit('Could not log in as root on the serial console')


if __name__ == '__main__':
    path, password, command, seconds, log = sys.argv[1:]
    print(run(Console(path, int(seconds), log), password, command))
