#!/usr/bin/python3
"""Controlled release executable: configuration must reach the service consumer."""
import json
import os
from pathlib import Path
import sys


def consume():
    case = Path(os.environ['APP_FIXTURE'])
    executable = Path(sys.argv[0])
    if executable.read_bytes() != (case / 'archive/filebrowser').read_bytes():
        return 91
    if os.environ['APP_CASE'] == 'homeassistant':
        if (Path.home() / '.filebrowser').read_text().strip() != '2.23.0':
            return 93
    args = sys.argv[1:]
    with (case / 'filebrowser-calls').open('a') as calls:
        calls.write(json.dumps({'executable': str(executable), 'args': args}) + '\n')
    database = case / 'filebrowser.json'
    if args == ['config', 'init', '-a', '0.0.0.0']:
        config = {'address': args[-1], 'users': {}}
    elif args == ['config', 'set', '-a', '0.0.0.0']:
        config = json.loads(database.read_text())
        config['address'] = args[-1]
    elif len(args) == 5 and args[:3] == ['users', 'add', 'admin'] and args[-1] == '--perm.admin':
        config = json.loads(database.read_text())
        config['users']['admin'] = {'password': args[3], 'admin': True}
    elif args == ['-r', '/']:
        config = json.loads(database.read_text())
        (case / 'service-consumer.json').write_text(json.dumps(config))
        return 0
    else:
        return 92
    database.write_text(json.dumps(config))
    return 0


if __name__ == '__main__':
    sys.exit(consume())
