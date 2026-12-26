#!/usr/bin/env python3
"""Download the external inputs of the guest suites and describe them for tests/run.

    python3 -B tests/guest-suites/inputs.py <new directory>
    python3 -B tests/guest-suites/inputs.py --hooks <new directory>

Everything comes from the public sources pinned in inputs.json beside this file. The
first form writes <directory>/parameters.json: suite name -> the "parameters" object of
its operation. The second only makes what tests/runtime-hooks reads, and the directory
itself is the MAINTENANCE_REFERENCES of those hooks.

Run it as root in the guest: tests/run accepts only files root owns. The full form runs
the downloaded Node.js: pnpm once, to record what it says about a stale lockfile, and npm
to build BgUtil.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from email.utils import parsedate_to_datetime
import gzip
import hashlib
import http.client
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tarfile
from threading import BoundedSemaphore
import time
import urllib.error
from urllib.parse import urlsplit
import urllib.request

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / 'lib'))
from test_context import AdmissionError, safe_parents, sha, source_files
from test_registry import INPUT_BINDINGS, REGISTRY

STALE = 'ERR_PNPM_OUTDATED_LOCKFILE'
# raw.githubusercontent.com serves most files and answers 503 when it is busy.
PER_HOST = 2
ATTEMPTS = 8
LONGEST_WAIT = 120


# ==============================================================================
# Files
# ==============================================================================

def asked_wait(headers):
    """The seconds a server asks for in Retry-After, which is a number or a date."""
    value = (headers.get('Retry-After') or '').strip() if headers else ''
    if value.isdecimal():
        return int(value)
    try:
        return max(0, parsedate_to_datetime(value).timestamp() - time.time())
    except (TypeError, ValueError):
        return 0


def retry_wait(attempt, error):
    """Seconds before the next attempt: 5, 10, 20 and so on, or longer if the server says so."""
    return min(LONGEST_WAIT, max(5 * 2 ** (attempt - 1), asked_wait(getattr(error, 'headers', None))))


def download(url, target, digest):
    """Fetch one pinned file. Only bytes with the pinned SHA256 reach the target."""
    target.parent.mkdir(parents=True, exist_ok=True)
    partial = target.with_name(target.name + '.partial')
    for attempt in range(1, ATTEMPTS + 1):
        try:
            found = hashlib.sha256()
            with urllib.request.urlopen(url, timeout=60) as response, partial.open('wb') as out:
                while chunk := response.read(1 << 20):
                    found.update(chunk)
                    out.write(chunk)
            if found.hexdigest() != digest:
                raise OSError(f'SHA256 is {found.hexdigest()}, pinned is {digest}')
            partial.rename(target)
            return
        except (OSError, http.client.HTTPException) as error:
            gone = isinstance(error, urllib.error.HTTPError) and error.code in (404, 410)
            if gone or attempt == ATTEMPTS:
                raise SystemExit(f'Cannot get {url}: {error}') from error
            wait = retry_wait(attempt, error)
            print(f'{url}: {error}, next try in {wait:.0f} seconds', file=sys.stderr, flush=True)
            time.sleep(wait)


def download_all(wanted):
    """Fetch several hosts at once, but only a few files at a time from each."""
    wanted = list(wanted)
    turns = {urlsplit(url).hostname: BoundedSemaphore(PER_HOST) for url, _, _ in wanted}

    def fetch(item):
        with turns[urlsplit(item[0]).hostname]:
            download(*item)

    with ThreadPoolExecutor(8) as pool:
        list(pool.map(fetch, wanted))


def unpack(archive, prefix, target):
    """Write the regular files below a prefix, or the one file it names."""
    written = 0
    with tarfile.open(archive, 'r:*') as members:
        for member in members:
            if member.name != prefix and not member.name.startswith(prefix + '/'):
                continue
            if member.isdir():
                continue
            relative = member.name[len(prefix) + 1:]
            if not member.isreg() or '..' in Path(relative).parts:
                raise SystemExit(f'{archive.name}: unexpected member {member.name}')
            path = target / relative if relative else target
            path.parent.mkdir(parents=True, exist_ok=True)
            with members.extractfile(member) as source, path.open('xb') as out:
                shutil.copyfileobj(source, out)
            path.chmod(0o755 if member.mode & 0o100 else 0o644)
            written += 1
    if not written:
        raise SystemExit(f'{archive.name}: no {prefix}')


def file_value(path):
    return {'path': str(path), 'sha256': sha(path.read_bytes())}


def tree_value(root, manifests):
    """The manifest of a finished tree, projected by the code that later checks it."""
    manifests.mkdir(exist_ok=True)
    manifest = manifests / (root.name + '.json')
    manifest.write_text(json.dumps({'root': str(root), 'files': source_files(root)}, indent=1) + '\n')
    return file_value(manifest)


# ==============================================================================
# Inputs
# ==============================================================================

def tree_downloads(sources, root):
    """(url, target, SHA256) for each file of a pinned tree."""
    for source in sources:
        if 'url' in source:
            yield source['url'], root / source['target'], source['sha256']
            continue
        base = f'https://raw.githubusercontent.com/{source["github"]}/{source["commit"]}/'
        for path, digest in source['files'].items():
            yield base + path, root / source['target'] / path, digest


def is_stale_lockfile_report(output):
    """The same question scripts/lxc/paperclip.sh asks of pnpm's output."""
    records = [json.loads(line) for line in output.splitlines() if line.startswith('{')]
    errors = [record for record in records if record.get('level') == 'error']
    return bool(errors) and all(
        record.get('name') == 'pnpm' and record.get('code') == STALE
        and record.get('err', {}).get('code') == STALE for record in errors)


def record_stale_lockfile(node, pnpm, work, target):
    """Let pnpm lock a small project, change its package.json, and keep pnpm's answer."""
    project = work / 'stale-lockfile'
    home = work / 'home'
    project.mkdir()
    home.mkdir()
    environment = {'PATH': f'{node.parent}:/usr/bin:/bin', 'HOME': str(home), 'TMPDIR': str(work), 'CI': 'true'}

    def install(version, *options):
        (project / 'package.json').write_text(json.dumps(
            {'name': 'stale-lockfile', 'version': '1.0.0', 'private': True, 'dependencies': {'is-number': version}}))
        return subprocess.run([node, pnpm / 'bin/pnpm.cjs', 'install', '--ignore-scripts', *options], cwd=project,
                              env=environment, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, text=True, timeout=300)

    locked = install('6.0.0', '--lockfile-only')
    if locked.returncode or not (project / 'pnpm-lock.yaml').is_file():
        raise SystemExit(f'pnpm made no lockfile (status {locked.returncode}):\n{locked.stdout}')
    stale = install('7.0.0', '--frozen-lockfile', '--reporter=ndjson')
    if stale.returncode != 1 or not is_stale_lockfile_report(stale.stdout):
        raise SystemExit(f'pnpm did not report a stale lockfile (status {stale.returncode}):\n{stale.stdout}')
    target.write_text(stale.stdout)


def repack_python(archive, directory, target):
    """uv finds a managed Python by the name of its directory, which uv itself gives it."""
    with tarfile.open(archive, 'r:gz') as source, target.open('xb') as raw, \
            gzip.GzipFile('', 'wb', 6, raw, 0) as packed, \
            tarfile.open(fileobj=packed, mode='w', format=tarfile.GNU_FORMAT) as out:
        for member in source:
            top, slash, rest = member.name.partition('/')
            if top != 'python' or member.islnk():
                raise SystemExit(f'{archive.name}: unexpected member {member.name}')
            member.name = directory + slash + rest
            member.pax_headers = {}
            out.addfile(member, source.extractfile(member) if member.isreg() else None)


def bundle_repository(repository, commit, work, target):
    """The history up to one commit as a bundle that git can clone and pull master from."""
    bare = work / 'repository.git'
    environment = {'PATH': os.environ['PATH'], 'HOME': str(work), 'GIT_CONFIG_NOSYSTEM': '1', 'GIT_TERMINAL_PROMPT': '0'}

    def git(*arguments):
        subprocess.run(['git', '-C', bare, *arguments], env=environment, check=True, stdout=subprocess.DEVNULL)

    bare.mkdir()
    git('init', '-q', '--bare')
    git('symbolic-ref', 'HEAD', 'refs/heads/master')
    git('fetch', '-q', '--no-tags', repository, f'{commit}:refs/heads/master')
    git('bundle', 'create', '-q', target, 'HEAD', 'refs/heads/master')


def lazylibrarian_fixture(pins, root, work):
    """The flat directory tests/lib/lazylibrarian-native.py pushes into its container."""
    root.mkdir()
    uv, python = pins['uv'], pins['python']
    download_all([(uv['url'], root / 'uv.tar.gz', uv['sha256']),
                  (python['url'], work / 'python.tar.gz', python['sha256'])])
    repack_python(work / 'python.tar.gz', python['directory'], root / 'python.tar.gz')
    bundle_repository(pins['repository'], pins['commit'], work, root / 'upstream.bundle')
    artifacts = {path.name: {'bytes': path.stat().st_size, 'sha256': sha(path.read_bytes())}
                 for path in sorted(root.iterdir())}
    (root / 'fixture.json').write_text(json.dumps(
        {'commit': pins['commit'], 'uv': uv['version'], 'python': python['version'],
         'python_directory': python['directory'], 'artifacts': artifacts}, indent=1) + '\n')


def tubearchivist_fixtures(nginx, node, npm, root, work):
    """Add the programs that maintenance-tubearchivist runs to its tree with the BgUtil source.

    The build is that of scripts/lxc/tubearchivist.sh, made fit for an input tree: no links,
    and no install scripts. The only one a build needs gets canvas, which jsdom works without.
    """
    with (work / 'nginx.tar').open('xb') as out:
        subprocess.run(['dpkg-deb', '--fsys-tarfile', nginx], check=True, stdout=out)
    unpack(work / 'nginx.tar', './usr/sbin/nginx', root / 'nginx')
    (root / 'usr/bin').mkdir(parents=True)
    shutil.copy(node, root / 'usr/bin/node')
    server = root / 'opt/ta-bgutil/server'
    environment = {'PATH': f'{node.parent}:/usr/bin:/bin', 'HOME': str(work), 'TMPDIR': str(work), 'CI': 'true',
                   'npm_config_audit': 'false', 'npm_config_fund': 'false',
                   'npm_config_bin_links': 'false', 'npm_config_ignore_scripts': 'true'}
    for command in ([npm, 'ci'], [server / 'node_modules/typescript/bin/tsc'], [npm, 'prune', '--omit=dev']):
        subprocess.run([node, *command], cwd=server, env=environment, stdin=subprocess.DEVNULL, check=True, timeout=900)


def suite_parameters(values):
    """Hand each suite the inputs its first mode requires, by the registry's own table."""
    result = {}
    for name, suite in REGISTRY.items():
        required = [key for key, rule in INPUT_BINDINGS[name, suite.modes[0]].items() if rule.required]
        if missing := [key for key in required if key not in values]:
            raise SystemExit(f'{name}: no public source for {", ".join(missing)}')
        if required:
            result[name] = {key: values[key] for key in required}
    return result


# ==============================================================================
# The two forms
# ==============================================================================

def build_hooks(pins, directory):
    sources = [source for source in pins['trees']['maintenance_references'] if source.get('hooks')]
    download_all(tree_downloads(sources, directory))


def build_all(pins, directory):
    if platform.machine() != 'x86_64':
        raise SystemExit(f'The pinned programs are for x86_64, this is {platform.machine()}')
    work, files, tools, trees = (directory / name for name in ('work', 'files', 'tools', 'trees'))
    for path in (work, files, tools, trees):
        path.mkdir()
    named = {'apprise_asset': files / 'base.css', 'apprise_supervisor': files / 'supervisord.conf',
             'gpg_fixture': files / 'public-key.gpg'}
    archives = {name: work / 'archives' / name for name in pins['archives']}
    download_all([item for name, sources in pins['trees'].items() for item in tree_downloads(sources, trees / name)]
                 + [(pins['files'][name]['url'], path, pins['files'][name]['sha256']) for name, path in named.items()]
                 + [(pins['archives'][name]['url'], path, pins['archives'][name]['sha256'])
                    for name, path in archives.items()])

    release = Path(pins['archives']['node']['url']).name.removesuffix('.tar.gz')
    npm = tools / 'node/lib/node_modules/npm'
    named |= {'alpine_busybox': tools / 'busybox.static', 'maintenance_caddy': tools / 'caddy',
              'runtime_node': tools / 'node/bin/node', 'runtime_npm': npm / 'bin/npm-cli.js'}
    unpack(archives['busybox'], 'bin/busybox.static', named['alpine_busybox'])
    unpack(archives['caddy'], 'caddy', named['maintenance_caddy'])
    unpack(archives['node'], release + '/bin/node', named['runtime_node'])
    unpack(archives['node'], release + '/lib/node_modules/npm', npm)
    unpack(archives['pnpm'], 'package', work / 'pnpm')
    record_stale_lockfile(named['runtime_node'], work / 'pnpm', work,
                          trees / 'runtime_extra_references/pnpm-stale-lockfile-native.ndjson')
    lazylibrarian_fixture(pins['lazylibrarian'], trees / 'lazylibrarian_fixture', work)
    tubearchivist_fixtures(archives['nginx'], named['runtime_node'], named['runtime_npm'],
                           trees / 'ta_native_fixtures', work)

    values = {name: file_value(path) for name, path in named.items()}
    values |= {root.name: tree_value(root, directory / 'manifests') for root in sorted(trees.iterdir())}
    # Where the asset lies below apprise_api/static, which the web server publishes as /s.
    values['apprise_asset_path'] = pins['files']['apprise_asset']['url'].partition('/static/')[2]
    shutil.rmtree(work)
    (directory / 'parameters.json').write_text(json.dumps(suite_parameters(values), indent=1) + '\n')


def main():
    parser = argparse.ArgumentParser(description='Download the pinned inputs of the guest suites.')
    parser.add_argument('--hooks', action='store_true', help='only what tests/runtime-hooks reads')
    parser.add_argument('directory', type=Path)
    options = parser.parse_args()
    os.umask(0o022)
    directory = options.directory.resolve()
    directory.mkdir(parents=True, exist_ok=True)
    if any(directory.iterdir()):
        raise SystemExit(f'{directory} is not empty')
    if os.geteuid() == 0:
        try:
            safe_parents(directory, root=True)
        except AdmissionError as error:
            raise SystemExit(f'tests/run would refuse files in {directory}: {error}') from error
    else:
        print('Not root: tests/run will not accept these files', file=sys.stderr)
    pins = json.loads((HERE / 'inputs.json').read_text())
    (build_hooks if options.hooks else build_all)(pins, directory)


if __name__ == '__main__':
    main()
