"""Describe this guest to tests/run, and carry evidence of its containers outside.

    python3 -B tests/guest-suites/context.py <command> [argument ...]

guest.sh and run.sh call it as root in the Proxmox VE guest that
tests/vm-installs/proxmox.sh starts. It reads every fact from the machine, with the
functions that tests/run later checks them with, and refuses when one is missing.
"""
from dataclasses import asdict
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import sqlite3
import subprocess
import sys
import tarfile

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / 'lib'))
from test_context import Resource, exclusive_json, filesystem, load_json, query, read_custody, require, sha, source_files
from test_pve import NativePVE
from test_registry import INPUT_BINDINGS, policy

CHECKOUT = HERE.parent.parent
STATE = Path('/var/lib/scripts-underground')
WORK = STATE / 'test-workflow-runs/ci'
SOURCE = WORK / 'source'
# The same commit with the built website and the npm packages in ignored directories.
BUILT_SOURCE = WORK / 'source-built'
# Beside the source: tests/run makes only the source's own directory in a container, and
# there "pct push" reports success for a file whose directory is missing.
HISTORY = WORK / 'main.bundle'
INPUTS = WORK / 'inputs'
TEMPLATES = STATE / 'pve/template/cache'
CONTEXTS = STATE / 'test-workflow-contexts'
CUSTODY = CONTEXTS / 'custody'

GIB = 1024 ** 3
BRIDGE, STORAGE, TEMPLATE_STORAGE, VOLUME_GROUP, POOL = 'vmbr0', 'su-thin', 'su-files', 'su_data', 'nested'
RECEIVER_TMPDIR = '/var/lib/scripts-underground-test/tmp'

# Container ID, cores, MiB of memory and GiB of disk. The apps get their own defaults.
CONTAINERS = {
    ('calibre-web-automated', 'nested-install'): (2010, 2, 2048, 8),
    ('odysseus', 'nested-install'): (2011, 2, 4096, 8),
    ('romm-live-verification', 'installed-probe'): (2020, 2, 4096, 20),
    ('uv-project-version', 'live-runtime'): (2021, 2, 2048, 8),
    ('codeberg-release', 'live'): (2022, 2, 2048, 8),
    ('codeberg-release', 'bundle'): (2023, 2, 2048, 8),
    ('github-force-deploy', 'live-runtime'): (2024, 2, 4096, 16),
    ('romm-player-serving', 'live-runtime'): (2025, 2, 2048, 10),
    ('maintenance-kosmozoo-native', 'live-runtime'): (2026, 2, 2048, 8),
    ('migration-dragonfly-native', 'live-runtime'): (2027, 2, 2048, 8),
    ('maintenance-lazylibrarian-native', 'bundle'): (2028, 2, 2048, 8),
    ('maintenance-globnotes-lxc', 'native-app'): (2113, 2, 2048, 8),
}
GLOBNOTES = ('maintenance-globnotes-lxc', 'native-app')
GLOBNOTES_OPERATIONS = (('maintenance-globnotes-lxc', 'guard'), GLOBNOTES, ('globnotes-browser', 'installed-probe'))
# These find their container already installed, so they need its creation record.
INSTALLED_FIRST = {('romm-live-verification', 'installed-probe'), GLOBNOTES}


# ==============================================================================
# This machine
# ==============================================================================

def bridge_address():
    rows = load_json(query(['/usr/sbin/ip', '-j', 'address', 'show', 'dev', BRIDGE]))
    address, = [item['local'] for row in rows for item in row['addr_info'] if item['family'] == 'inet']
    return address


def network_card():
    """The one real card below the bridge; containers add virtual ones beside it."""
    card, = [port.name for port in Path('/sys/class/net', BRIDGE, 'brif').iterdir()
             if Path('/sys/class/net', port.name, 'device').exists()]
    return Path('/sys/class/net', card, 'address').read_text().strip()


def identity():
    return dict(name=os.uname().nodename, mac=network_card(),
                uuid=Path('/sys/class/dmi/id/product_uuid').read_text().strip().lower())


def file_reference(path):
    return dict(path=str(path), sha256=sha(path.read_bytes()))


def record_machine(group, repository, run_id, attempt, commit):
    """The files behind the target's two provenance hashes, and its receipt.

    No person owns this guest and nobody inspected it. The files say so, and say which
    run made it and what was found in it.
    """
    who = identity()
    exclusive_json(CUSTODY / 'owner.json', dict(
        kind='throwaway CI guest', **who, group=group, repository=repository, commit=commit,
        run_id=run_id, run_attempt=attempt,
        statement='Started by this workflow run for its own tests and lost with the runner. '
                  'It holds nothing that belongs to anyone.'))
    exclusive_json(CUSTODY / 'readiness.json', dict(
        kind='state before the first suite', **who, kernel=os.uname().release,
        proxmox_ve=query(['/usr/bin/pveversion', '--verbose']), storages=query(['/usr/sbin/pvesm', 'status']),
        volumes=load_json(query(['/usr/sbin/lvs', '-a', '--units', 'b', '--reportformat', 'json'])),
        template=template()))
    exclusive_json(CUSTODY / 'target.json', dict(
        **who, owner_receipt_sha256=file_reference(CUSTODY / 'owner.json')['sha256'],
        readiness_sha256=file_reference(CUSTODY / 'readiness.json')['sha256']))


def target():
    receipt = CUSTODY / 'target.json'
    return dict(**identity(), receipt=str(receipt), receipt_sha256=file_reference(receipt)['sha256'],
                root_fs=filesystem('/'), workspace_fs=filesystem(WORK), workspace=str(WORK),
                disks={device: query(['/usr/bin/lsblk', '-dn', '-o', 'SERIAL', '/dev/' + device])
                       for device in ('vda', 'vdb')})


# ==============================================================================
# The source under test
# ==============================================================================

def git(root, *arguments):
    subprocess.run(['/usr/bin/git', '-C', str(root), *arguments], check=True)


def make_source():
    """The checkout arrives without its history, so it becomes one commit of its own."""
    shutil.copytree(CHECKOUT, SOURCE)
    git(SOURCE, 'init', '-q', '-b', 'main')
    # Everything in a checkout is tracked, also what .gitignore would leave out.
    git(SOURCE, 'add', '--all', '--force')
    git(SOURCE, '-c', 'user.name=Guest suites', '-c', 'user.email=guest-suites@localhost.invalid',
        'commit', '-q', '-m', 'The checkout of this workflow run')
    git(SOURCE, 'bundle', 'create', '-q', str(HISTORY), 'main')
    HISTORY.chmod(0o444)


def source_record(root):
    files = source_files(root)
    command = ['/usr/bin/git', '-C', str(root)]
    index = query(command + ['ls-files', '--stage']) + '\n'
    return dict(path=str(root), base_commit=query(command + ['rev-parse', 'HEAD']),
                history=str(HISTORY), history_sha256=sha(HISTORY.read_bytes()),
                files=files, tree_sha256=sha(json.dumps(files, sort_keys=True, separators=(',', ':')).encode()),
                index_sha256=sha(index.encode()), new_files=[])


# ==============================================================================
# Operations
# ==============================================================================

def template():
    path, = TEMPLATES.glob('debian-13-standard_*')
    return dict(template=path.name, template_sha256=sha(path.read_bytes()))


def scratch(suite, mode):
    """(runs, TMPDIR) of an operation."""
    if (suite, mode) in GLOBNOTES_OPERATIONS:
        # Its own manifest wants the TMPDIR directly below the workspace.
        return WORK / 'tmp', WORK / 'tmp'
    runs = WORK / 'runs' / f'{suite}-{mode}'
    return runs, runs / 'tmp'


def draw_container(ctid, cpu, ram, disk, lineage, address, archive):
    """The container one operation may make: {nested, native} as tests/run wants them.

    Its tag, name and network address are random, so nothing older can pass for it. The
    volume does not exist yet; "pending" is the framework's word for its UUID until then.
    """
    token = secrets.token_hex(16)
    mac = ':'.join(['02', *(token[i:i + 2] for i in range(0, 10, 2))])
    nested = Resource(ctid, 'su-workflow-' + token, mac, 'su-ci-' + token[:12], STORAGE, f'vm-{ctid}-disk-0', 'pending')
    native = dict(bridge=BRIDGE, address=address, storage=STORAGE, template_storage=TEMPLATE_STORAGE,
                  vg=VOLUME_GROUP, pool=POOL, cpu=cpu, ram=ram, disk=disk, **archive,
                  receiver_tmpdir=RECEIVER_TMPDIR, lineage=lineage,
                  budgets=dict(root_free=4 * GIB, workspace_peak=2 * GIB, thin_peak=disk * GIB,
                               memory_peak=(ram + 512) * 1024 ** 2))
    return dict(nested=asdict(nested), native=native)


def container(suite, mode):
    path = CUSTODY / f'container-{suite}-{mode}.json'
    if not path.exists():
        runs, tmpdir = scratch(suite, mode)
        tmpdir.mkdir(parents=True, exist_ok=True)
        # Suites that install through the framework keep the record themselves.
        lineage = None if mode == 'nested-install' else str(runs / 'creation.json')
        exclusive_json(path, draw_container(*CONTAINERS[suite, mode], lineage, bridge_address(), template()))
    return read_custody(path)


def parameters(suite, mode, delivered):
    """What inputs.py delivered for a suite, or a refusal that names what is missing."""
    table = INPUT_BINDINGS[suite, mode]
    values = {name: value for name, value in delivered.get(suite, {}).items() if name in table}
    missing = [name for name, rule in table.items() if rule.required and name not in values]
    if missing:
        raise SystemExit(f'inputs.py wrote no {", ".join(missing)} for {suite}')
    return values


def delivered_inputs():
    path = INPUTS / 'parameters.json'
    return json.loads(path.read_text()) if path.exists() else {}


def operation(suite, mode, runs, tmpdir, deadline=3000, **more):
    _, role, effects = policy(suite, mode)
    result = dict(run_id=f'{suite}-{mode}', suite=suite, mode=mode, role=role, effects=effects,
                  runs=str(runs), tmpdir=str(tmpdir), deadline=deadline, inputs=[], nested=[],
                  parameters=parameters(suite, mode, delivered_inputs()))
    return result | more


def container_operation(suite, mode, runs, tmpdir, made=None, **more):
    made = made or container(suite, mode)
    if suite == 'calibre-web-automated':
        more['inputs'] = [file_reference(SOURCE / 'tests/assets/the-raven-noimages.epub')]
    return operation(suite, mode, runs, tmpdir, **{'deadline': 3600, 'nested': [made['nested']], 'native': made['native']} | more)


def operations(suite, mode):
    """The operation of a suite, after or before the ones it looks up in its context."""
    runs, tmpdir = scratch(suite, mode)
    if suite == 'workflow-ownership':
        # The container that suite pretends to have. No real one is made.
        model = Resource(2012, 'su-test-token', '52:54:00:aa:bb:cc', 'su-fixture', 'su-thin', 'vm-2012-disk-0', 'initial-uuid')
        return [operation(suite, mode, runs, tmpdir, nested=[asdict(model)])]
    if suite == 'workflow-entrypoints':
        # It admits these from its own context, up to the point where they would start.
        apps = [container_operation(app, 'nested-install', runs, tmpdir, deadline=3000)
                for app in ('calibre-web-automated', 'odysseus')]
        others = [operation(*other, runs, tmpdir) for other in (
            ('contribution', 'contribution'), ('maintenance-current-hardening', 'fixture'),
            ('maintenance-package-force', 'fixture'))]
        return [operation(suite, mode, runs, tmpdir), *apps, *others]
    if (suite, mode) in GLOBNOTES_OPERATIONS:
        manifest = [file_reference(CUSTODY / 'globnotes.json')]
        return [container_operation(*item, runs, tmpdir, made=container(*GLOBNOTES), inputs=manifest)
                for item in GLOBNOTES_OPERATIONS]
    if (suite, mode) not in CONTAINERS:
        return [operation(suite, mode, runs, tmpdir)]
    result = [container_operation(suite, mode, runs, tmpdir)]
    if suite == 'romm-player-serving':
        result.append(container_operation(suite, 'setup', runs, tmpdir, made=container(suite, mode)))
    return result


def context_path(suite, mode):
    name = 'globnotes' if (suite, mode) in GLOBNOTES_OPERATIONS else f'{suite}-{mode}'
    return CONTEXTS / (name + '.json')


def write_context(suite, mode):
    """Write the context once, and print what a caller of tests/run needs."""
    path = context_path(suite, mode)
    _, tmpdir = scratch(suite, mode)
    root = BUILT_SOURCE if suite == 'proxmox-mcp' else SOURCE
    if not path.exists():
        tmpdir.mkdir(parents=True, exist_ok=True)
        protected = [CUSTODY / name for name in ('owner.json', 'readiness.json', 'target.json')]
        exclusive_json(path, dict(schema=1, target=target(), source=source_record(root),
                                  operations=operations(suite, mode),
                                  protection=dict(files=[file_reference(item) for item in protected])))
    print(path, tmpdir, root)


# ==============================================================================
# Containers that guest.sh installs
# ==============================================================================

def write_lineage(suite, mode):
    """Record the container that a successful install left, as Proxmox VE shows it."""
    require((suite, mode) in INSTALLED_FIRST, 'this suite makes its own container')
    made = container(suite, mode)
    observed = NativePVE.observe_static(made['nested']['ctid'], made['native'])
    require(observed is not None, 'the installed container is missing')
    exclusive_json(Path(made['native']['lineage']), dict(
        requested=made['nested'], observed=asdict(observed), status=0,
        source=source_record(SOURCE)['tree_sha256']))


def protect_globnotes_neighbours():
    """What the globnotes suite has to leave alone, as it was before the installation."""
    files = {}
    for path in sorted(CHECKOUT.rglob('*')):
        if path.is_file():
            status = path.stat()
            files[str(path.relative_to('/'))] = dict(mode=status.st_mode, uid=status.st_uid, gid=status.st_gid,
                                                     sha256=sha(path.read_bytes()))
    exclusive_json(CUSTODY / 'checkout.json', files)
    database = sqlite3.connect('file:/var/lib/pve-cluster/config.db?mode=ro', uri=True)
    rows = database.execute('select inode,parent,version,writer,mtime,type,name,data from tree order by inode')
    exclusive_json(CUSTODY / 'pve-tree.json',
                   [[item.hex() if isinstance(item, bytes) else item for item in row] for row in rows])
    volumes = load_json(query(['/usr/sbin/lvs', '--units', 'b', '--nosuffix', '--reportformat', 'json',
                               '-o', 'lv_name,lv_uuid,lv_size']))['report'][0]['lv']
    exclusive_json(CUSTODY / 'volumes.json', {
        row['lv_name']: dict(uuid=row['lv_uuid'], bytes=int(row['lv_size']), inactive=False)
        for row in volumes if row['lv_name'] in ('workspace', 'neighbour')})


def write_globnotes_manifest(state):
    """Hand the installed fixture to the globnotes suite, in the form its guard checks.

    state is the directory the installation was told to keep the application state in.
    """
    made = container(*GLOBNOTES)
    ctid, lineage = str(made['nested']['ctid']), read_custody(Path(made['native']['lineage']))
    volume = f'/dev/{VOLUME_GROUP}/vm-{ctid}-disk-0'
    volume_ids = dict(lv_uuid=lineage['observed']['volume_uuid'],
                      fs_uuid=query(['/usr/sbin/blkid', '-s', 'UUID', '-o', 'value', volume]))
    names = dict(mac=made['nested']['mac'], name=made['nested']['hostname'], state=state)
    address = load_json(query(['/usr/sbin/pct', 'exec', ctid, '--', 'ip', '-j', '-4', 'address', 'show', 'dev', 'eth0']))
    ip, = [item['local'] for item in address[0]['addr_info']]

    # The suite goes on from here, as after its own install stage.
    evidence = WORK / 'artifacts' / 'workflow-{}-{}'.format(*GLOBNOTES)
    evidence.mkdir(mode=0o700, parents=True)
    installer = SOURCE / 'scripts/lxc/globnotes.sh'
    (evidence / 'identity.json').write_text(json.dumps(dict(ctid=ctid, **names, **volume_ids)))
    (evidence / 'install.status').write_text(f'{lineage["status"]}\n')
    (evidence / 'installer.sha256').write_text(f'{sha(installer.read_bytes())}  {installer}\n')

    disk = Path('/sys/class/block/vda')
    url = f'http://{bridge_address()}'
    exclusive_json(CUSTODY / 'globnotes.json', dict(
        version=1, workspace=str(WORK),
        source=dict(tree=query(['/usr/bin/git', '-C', str(SOURCE), 'rev-parse', 'HEAD^{tree}']), uid=SOURCE.stat().st_uid),
        vm=dict(uuid=identity()['uuid'], root_uuid=filesystem('/')['uuid'],
                serial=(disk / 'serial').read_text().strip(), disk_bytes=int((disk / 'size').read_text()) * 512),
        protected=dict(checkout=file_reference(CUSTODY / 'checkout.json'), pve_tree=file_reference(CUSTODY / 'pve-tree.json'),
                       lvs=read_custody(CUSTODY / 'volumes.json'), retained_cts={}),
        fixtures={ctid: dict(role='custom', ip=ip, **names, **volume_ids, baseline=str(evidence), receipts={}, completed=False)},
        topology=dict(bridge=BRIDGE, storage=STORAGE, template_storage=TEMPLATE_STORAGE, vg=VOLUME_GROUP, pool=POOL,
                      root_prefix='/dev/' + VOLUME_GROUP, source_url=url + ':8000',
                      dependency_url=url + ':8001/dependency-v2.mjs')))


# ==============================================================================
# Evidence of a finished container
# ==============================================================================

def pending_receipt(suite, mode):
    runs, _ = scratch(suite, mode)
    found = list(runs.glob(f'{suite}-{mode}-*/preservation-pending-*.json'))
    require(len(found) == 1, f'{len(found)} finished runs of {suite}/{mode} wait for their evidence to be copied')
    return found[0]


def send_evidence(suite, mode):
    """The pending receipt and all files it lists, as a tar archive on standard output."""
    pending = pending_receipt(suite, mode)
    with tarfile.open(fileobj=sys.stdout.buffer, mode='w|') as archive:
        for path in [str(pending), *(item['path'] for item in read_custody(pending)['evidence'])]:
            archive.add(path, arcname=path.lstrip('/'), recursive=False)


def accept_acknowledgement(suite, mode):
    """Install the acknowledgement that preserve.py made outside, from standard input."""
    pending = pending_receipt(suite, mode)
    directory = CONTEXTS / 'acknowledgements'
    directory.mkdir(exist_ok=True)
    exclusive_json(directory / f'{pending.parent.name}-{pending.name}', load_json(sys.stdin.read()))


# ==============================================================================
# What a failed suite recorded
# ==============================================================================

def readable(text, lines=60):
    """The end of terminal output, without colors and overwritten progress lines."""
    text = re.sub(r'\x1b\[[0-9;?]*[a-zA-Z]', '', text).replace('\r', '\n')
    return '\n'.join([line for line in text.splitlines() if line.strip()][-lines:])


def failure_report(directory):
    """Why the last run below a directory failed: its errors, last failed commands and logs."""
    runs = [path for path in directory.glob('*') if path.is_dir() and path.name != 'tmp']
    if not runs:
        return 'It recorded no run.'
    run, report = max(runs, key=lambda path: path.stat().st_mtime_ns), []
    records = [(path, json.loads(path.read_text())) for path in sorted(run.glob('[0-9]*.json'))]
    report += [f'{path.stem.partition("-")[2]}: {data["error"]}' for path, data in records
               if path.stem.endswith(('-failure', '-refused')) and data.get('error')]
    report += [f'refused: {data["reason"]}' for path, data in records if path.stem.endswith('-native-refusal')]
    commands = [data for path, data in records if path.stem.endswith('-native-result') and data['status']]
    # Two, because the framework asks a question or two after a failed installer.
    report += [f'Failed command (status {data["status"]}): {data["tool"]} {" ".join(data["argv"])[:600]}\n'
               + readable(data['stdout'] + '\n' + data['stderr'], 40) for data in commands[-2:]]
    logs = sorted((path for path in run.iterdir() if path.suffix in ('.log', '.stderr')), key=lambda path: path.stat().st_mtime_ns)
    report += [f'End of {path.name}:\n{readable(path.read_text(errors="replace"))}' for path in logs[-2:] if path.stat().st_size]
    return '\n\n'.join([f'Records of {run.name}', *report])


def explain(suite, mode):
    runs, _ = scratch(suite, mode)
    print(failure_report(WORK / 'artifacts' if (suite, mode) in GLOBNOTES_OPERATIONS else runs))


COMMANDS = {
    'source': make_source,
    'machine': record_machine,
    'container': lambda suite, mode: print(json.dumps(container(suite, mode))),
    'context': write_context,
    'lineage': write_lineage,
    'globnotes-neighbours': protect_globnotes_neighbours,
    'globnotes-manifest': write_globnotes_manifest,
    'pending-run': lambda suite, mode: print(pending_receipt(suite, mode).parent.name),
    'evidence': send_evidence,
    'accept': accept_acknowledgement,
    'explain': explain,
}

if __name__ == '__main__':
    os.umask(0o022)
    COMMANDS[sys.argv[1]](*sys.argv[2:])
