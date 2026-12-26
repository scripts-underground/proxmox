"""Check evidence that was copied out of the guest, and acknowledge it.

    python3 -B tests/guest-suites/preserve.py <archive>

Runs outside the guest, on the archive that context.py sent. A finished run keeps its
container until such an acknowledgement exists, so this reads every copied byte back
from this machine's disk and compares it with the hash the guest recorded.
"""
import hashlib
import json
from pathlib import Path
import sys
import tarfile
import time

sys.dont_write_bytecode = True


def sha(data):
    return hashlib.sha256(data).hexdigest()


def read_archive(path):
    """(fact, bytes) per member; the first one is the pending receipt."""
    with tarfile.open(path) as archive:
        for member in archive:
            data = archive.extractfile(member).read()
            yield dict(path='/' + member.name, bytes=len(data), sha256=sha(data)), data


def wait_until(created_ns):
    """The guest's clock wrote created_ns and can be a moment ahead of this one."""
    ahead = created_ns - time.time_ns()
    if ahead > 60 * 10 ** 9:
        raise SystemExit(f'The clock of the guest is {ahead / 10 ** 9:.0f} seconds ahead')
    if ahead >= 0:
        time.sleep(ahead / 10 ** 9 + 0.01)


def acknowledge(path):
    members = read_archive(path)
    receipt, data = next(members)
    pending = json.loads(data)
    copied = [fact for fact, _ in members]
    if copied != pending['evidence']:
        raise SystemExit('The copy differs from the evidence that the guest recorded')
    wait_until(pending['created_ns'])
    archive = path.read_bytes()
    manifest = dict(schema=1, pending=receipt, files=copied, copied_at_ns=time.time_ns(),
                    destination=str(path.resolve()), archive_sha256=sha(archive), archive_bytes=len(archive))
    return dict(schema=1, pending_sha256=receipt['sha256'], external_manifest=manifest,
                external_manifest_sha256=sha(json.dumps(manifest, sort_keys=True).encode()))


if __name__ == '__main__':
    print(json.dumps(acknowledge(Path(sys.argv[1]))))
