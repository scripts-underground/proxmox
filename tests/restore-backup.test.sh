#!/usr/bin/env bash
# A failed restore keeps the backup store so the data can still be restored.
set -euo pipefail

systemd-detect-virt --vm --quiet || exit 1
: "${TMPDIR:?disk-backed TMPDIR required}"
case "$(realpath -e "$TMPDIR")" in /tmp | /tmp/*) exit 1 ;; esac
case "$(findmnt -rn -T "$TMPDIR" -o FSTYPE)" in '' | tmpfs | ramfs) exit 1 ;; esac
if [[ "${BACKUP_NS:-}" != 1 ]]; then
  BACKUP_NS=1 unshare -m --propagation private -- bash "$0"
  exit $?
fi

ROOT=$(realpath "$(dirname "${BASH_SOURCE[0]}")/..")
source "$ROOT/misc/tools.func"

work=$(mktemp -d)
trap 'printf "Evidence: %s\n" "$work"' EXIT
export HOME="$work/home" BACKUP_DIR="$work/store" NSAPP=restore-probe STD=''
mkdir "$HOME" "$work/data"

msg_info() { :; }
msg_ok() { :; }
msg_warn() { :; }
msg_error() { :; }

printf 'original' > "$work/data/config"
create_backup "$work/data/config"
printf 'changed by the update' > "$work/data/config"

cp() { return 1; }
rc=0
restore_backup || rc=$?
unset -f cp
[[ "$rc" != 0 ]]
[[ -f "$BACKUP_DIR/.manifest" ]]
[[ "$(< "$BACKUP_DIR/files$work/data/config")" == original ]]
printf 'PASS failed restore keeps the backup store\n'

restore_backup
[[ "$(< "$work/data/config")" == original ]]
[[ ! -e "$BACKUP_DIR" ]]
printf 'PASS successful restore returns the data and removes the store\n'

# Native filesystem outcomes; only named command failures below are injected.
# Each invocation cold-loads the public helpers, including conditional callers.
export ROOT work
python3 - << 'PY'
import os
from pathlib import Path
import shlex
import shutil
import stat
import subprocess
import tempfile
import unittest

ROOT = Path(os.environ['ROOT'])
WORK = Path(os.environ['work'])


def snapshot(path):
    """Read final bytes, modes, relative links and in-tree hardlink topology."""
    rows, inodes = {}, {}
    def visit(p, name):
        s = p.lstat()
        mode = stat.S_IMODE(s.st_mode)
        if p.is_symlink():
            rows[name] = ('link', mode, os.readlink(p))
        elif p.is_dir():
            rows[name] = ('dir', mode)
            for child in sorted(p.iterdir()):
                visit(child, name + '/' + child.name)
        else:
            rows[name] = ('file', mode, p.read_bytes())
            inodes.setdefault((s.st_dev, s.st_ino), []).append(name)
    visit(path, '.')
    return rows, sorted(sorted(names) for names in inodes.values() if len(names) > 1)


class BackupOutcomes(unittest.TestCase):
    def setUp(self):
        self.base = Path(tempfile.mkdtemp(prefix='backup-outcome.', dir=WORK))
        self.store = self.base / 'store'
        self.live = self.base / 'live data'
        self.live.mkdir(mode=0o750)
        (self.live / 'config').write_bytes(b'original\x00config\n')
        (self.live / 'config').chmod(0o640)
        (self.live / '.hidden').write_bytes(b'hidden')
        os.link(self.live / 'config', self.live / 'hardlink')
        (self.live / 'relative').symlink_to('config')
        (self.live / 'dangling').symlink_to('absent')
        (self.live / 'empty').mkdir(mode=0o711)
        self.original = snapshot(self.live)
        self.dest = Path(str(self.store) + '/files' + str(self.live))

    def call(self, body, inject=''):
        code = '''set -euo pipefail
source "$ROOT/misc/tools.func"
msg_info() { :; }; msg_ok() { printf 'OK %s\n' "$*"; }
msg_warn() { printf 'WARN %s\n' "$*" >&2; }; msg_error() { printf 'ERROR %s\n' "$*" >&2; }
''' + inject + '\n' + body
        env = dict(os.environ, BACKUP_DIR=str(self.store), LIVE=str(self.live), DEST=str(self.dest))
        result = subprocess.run(['bash', '-c', code], env=env, capture_output=True, timeout=20)
        self.output = result.stdout + result.stderr
        with (self.base / 'calls.log').open('ab') as f:
            f.write(code.encode() + b'\nSTATUS=' + str(result.returncode).encode() + b'\n' + result.stdout + result.stderr)
        return result.returncode

    def retained(self):
        return sorted(self.base.glob('store.incomplete.*/object'))

    def consume(self, path=None, expected=None):
        path = path or self.live
        expected = expected or self.original
        if path.is_dir() and not path.is_symlink():
            shutil.rmtree(path)
        else:
            path.unlink(missing_ok=True)
        path.write_bytes(b'wrong update topology')
        self.assertEqual(self.call('restore_backup'), 0)
        self.assertEqual(snapshot(path), expected)
        self.assertFalse(self.store.exists())

    def test_partial_directory_failure_retry_restores_original(self):
        fault = '''cp() {
  command mkdir -p "$DEST"
  command cp -a -- "$LIVE/config" "$DEST/config"
  builtin printf stale > "$DEST/stale"
  return 43
}'''
        failed_status = self.call('if create_backup "$LIVE"; then exit 90; fi', fault)
        partial = snapshot(self.dest)
        self.assertEqual(self.call('create_backup "$LIVE"'), 0)
        (self.live / 'config').write_bytes(b'partially updated')
        self.assertEqual(self.call('create_backup "$LIVE"'), 0)
        self.consume()
        self.assertEqual(failed_status, 43)
        self.assertEqual(len(self.retained()), 1)
        self.assertEqual(snapshot(self.retained()[0]), partial)

    def test_unmanifested_file_and_links_retry(self):
        for name in ('config', 'relative', 'dangling'):
            with self.subTest(name=name):
                path = self.live / name
                expected = snapshot(path)
                dest = Path(str(self.store) + '/files' + str(path))
                dest.parent.mkdir(parents=True, exist_ok=True)
                dest.symlink_to(self.base / 'external')
                (self.base / 'external').write_bytes(b'untouched outside target')
                self.assertEqual(self.call('create_backup "$LIVE/' + name + '"'), 0)
                self.assertEqual(snapshot(dest), expected)
                self.consume(path, expected)
                self.assertEqual((self.base / 'external').read_bytes(), b'untouched outside target')
        self.assertEqual(len(self.retained()), 3)
        self.assertTrue(all(p.is_symlink() for p in self.retained()))

    def test_create_manifest_lookup_failure_is_fatal(self):
        self.assertEqual(self.call('if create_backup "$LIVE"; then exit 90; fi', 'grep() { return 42; }'), 42)
        self.assertFalse(self.dest.exists())
        self.assertEqual(self.call('create_backup "$LIVE"'), 0)
        self.consume()

    def test_create_manifest_read_failure_retains_store(self):
        self.assertEqual(self.call('create_backup "$LIVE/config"'), 0)
        before = snapshot(self.store)
        self.assertEqual(self.call('if create_backup "$LIVE"; then exit 90; fi', 'cat() { return 44; }'), 44)
        self.assertEqual(snapshot(self.store), before)
        self.assertEqual(self.call('create_backup "$LIVE"'), 0)
        self.consume()

    def test_manifest_write_failure_retry(self):
        # Inject failed append in both old echo and checked printf versions;
        # actual copy operations still complete on disk.
        fault = '''echo() { [[ "$*" != "$LIVE" ]] || return 46; builtin echo "$@"; }
printf() { [[ "${2:-}" != "$LIVE" ]] || return 46; builtin printf "$@"; }'''
        self.assertEqual(self.call('if create_backup "$LIVE"; then exit 90; fi', fault), 46)
        copied = snapshot(self.dest)
        self.assertEqual(self.call('create_backup "$LIVE"'), 0)
        self.assertEqual(len(self.retained()), 1)
        self.consume()
        self.assertEqual(snapshot(self.retained()[0]), copied)

    def test_restore_native_manifest_read_failure(self):
        self.assertEqual(self.call('create_backup "$LIVE"'), 0)
        manifest = self.store / '.manifest'
        manifest.unlink()
        # Actual kernel EIO reading process memory at offset0, not a cat mock.
        manifest.symlink_to('/proc/self/mem')
        result = self.call('restore_backup')
        self.assertNotEqual(result, 0)
        self.assertTrue(manifest.is_symlink())
        self.assertEqual(snapshot(self.dest), self.original)
        manifest.unlink()
        manifest.write_text(str(self.live) + '\n')
        self.consume()

    def test_restore_partial_read_status_and_originals(self):
        self.assertEqual(self.call('create_backup "$LIVE"'), 0)
        before = snapshot(self.store)
        fault = 'cat() { builtin printf "%s\\n" "$LIVE"; return 48; }'
        self.assertEqual(self.call('restore_backup', fault), 48)
        self.assertEqual(snapshot(self.store), before)
        self.consume()

    def test_restore_missing_certified_object_is_not_success(self):
        self.assertEqual(self.call('create_backup "$LIVE"'), 0)
        saved = self.base / 'saved'
        self.dest.rename(saved)
        self.assertEqual(self.call('restore_backup'), 252)
        self.assertTrue((self.store / '.manifest').exists())
        saved.rename(self.dest)
        self.consume()

    def test_restore_retains_unknown_file_directory_and_dangling_link(self):
        self.assertEqual(self.call('create_backup "$LIVE"'), 0)
        unknown = self.store / 'files' / 'unknown'
        unknown.mkdir(mode=0o710)
        (unknown / '.partial').write_bytes(b'uncertified original')
        (unknown / 'dangling').symlink_to('missing')
        (self.store / '.unknown').write_bytes(b'unknown root data')
        before = snapshot(self.store)
        self.consume()
        self.assertEqual(len(self.retained()), 1)
        self.assertEqual(snapshot(self.retained()[0]), before)

    def test_restore_copy_failure_status_and_retry(self):
        self.assertEqual(self.call('create_backup "$LIVE"'), 0)
        self.assertEqual(self.call('restore_backup', 'cp() { return 47; }'), 47)
        self.assertEqual(snapshot(self.dest), self.original)
        self.assertEqual(self.call('restore_backup'), 0)
        self.assertEqual(snapshot(self.live), self.original)
        self.assertFalse(self.store.exists())

    def test_creation_failures_are_fatal_with_original_status(self):
        for command, status in (('mkdir', 51), ('touch', 52)):
            with self.subTest(command=command):
                self.assertEqual(self.call('if create_backup "$LIVE"; then exit 90; fi', command + '() { return ' + str(status) + '; }'), status)
        self.assertEqual(self.call('create_backup "$LIVE"'), 0)
        self.consume()

    def test_no_paths_missing_source_and_missing_store_are_noops(self):
        self.assertEqual(self.call('create_backup; restore_backup'), 0)
        self.assertFalse(self.store.exists())
        self.assertEqual(self.call('create_backup "$LIVE/missing"'), 0)
        self.assertEqual(self.call('restore_backup'), 0)
        self.assertFalse(self.store.exists())
        self.assertEqual(snapshot(self.live), self.original)

    def test_parent_first_changed_child_is_not_recopied(self):
        self.assertEqual(self.call('create_backup "$LIVE"'), 0)
        (self.live / 'config').write_bytes(b'changed since certification')
        self.assertEqual(self.call('create_backup "$LIVE/config" "$LIVE/relative"'), 0)
        self.consume()

    def test_child_first_changed_child_extends_parent_coverage(self):
        child = self.live / 'protected'
        child.mkdir(mode=0o710)
        (child / 'value').write_bytes(b'first certified child')
        (child / 'value').chmod(0o600)
        os.link(child / 'value', child / 'second')
        (child / 'dangling').symlink_to('missing')
        self.original = snapshot(self.live)
        self.assertEqual(self.call('create_backup "$LIVE/protected"'), 0)
        (self.dest / 'uncertified').write_bytes(b'uncertified original retained')
        (child / 'value').write_bytes(b'changed live child')
        child.chmod(0o755)
        self.assertEqual(self.call('create_backup "$LIVE"'), 0)
        self.consume()
        self.assertTrue(any((p / 'uncertified').is_file() and (p / 'uncertified').read_bytes() == b'uncertified original retained'
                            for p in self.retained()))

    def test_same_call_child_first_and_parent_first_overlap(self):
        for args in ('"$LIVE/config" "$LIVE"', '"$LIVE" "$LIVE/config"'):
            with self.subTest(args=args):
                self.assertEqual(self.call('create_backup ' + args), 0)
                self.consume()

    def test_failed_parent_extension_keeps_certified_child_for_retry(self):
        self.assertEqual(self.call('create_backup "$LIVE/config"'), 0)
        child_before = snapshot(self.dest / 'config')
        (self.live / 'config').write_bytes(b'changed before failed extension')
        # Real partial preparation followed by a named copy fault.
        fault = '''cp() {
  command cp "$@"
  return 57
}'''
        self.assertEqual(self.call('create_backup "$LIVE"', fault), 57)
        self.assertEqual(snapshot(self.dest / 'config'), child_before)
        self.assertEqual(self.call('create_backup "$LIVE"'), 0)
        self.consume()

    def test_legacy_redundant_manifest_restores_ancestor_once(self):
        self.assertEqual(self.call('create_backup "$LIVE"'), 0)
        manifest = self.store / '.manifest'
        manifest.write_text(str(self.live / 'config') + '\n' + str(self.live) + '\n' + str(self.live / 'config') + '\n')
        self.consume()

    def test_saved_symlink_ancestor_is_never_traversed(self):
        external = self.base / 'external'
        external.mkdir()
        (external / 'data').write_bytes(b'outside original')
        (self.live / 'outside').symlink_to(external, target_is_directory=True)
        self.original = snapshot(self.live)
        self.assertEqual(self.call('create_backup "$LIVE"'), 0)
        before = snapshot(self.store)
        self.assertEqual(self.call('create_backup "$LIVE/outside/data"'), 252)
        self.assertEqual(snapshot(self.store), before)
        self.assertEqual((external / 'data').read_bytes(), b'outside original')
        self.consume()

    def test_failed_extension_publication_restores_active_coverage_then_retries(self):
        self.assertEqual(self.call('create_backup "$LIVE/config"'), 0)
        original_child = snapshot(self.dest / 'config')
        (self.live / 'config').write_bytes(b'changed live before publication')
        fault = '''mv() {
  for arg in "$@"; do [[ "$arg" != *.prepare.*/object ]] || return 58; done
  command mv "$@"
}'''
        self.assertEqual(self.call('create_backup "$LIVE"', fault), 58)
        self.assertEqual(snapshot(self.dest / 'config'), original_child)
        self.assertEqual(self.call('create_backup "$LIVE"'), 0)
        self.consume()

    def test_partial_manifest_write_does_not_certify_or_poison_retry(self):
        fault = '''echo() {
  if [[ "$*" == "$LIVE" ]]; then builtin printf '%s' "${LIVE:0:12}"; return 61; fi
  builtin echo "$@"
}
printf() {
  if [[ "${2:-}" == "$LIVE" ]]; then builtin printf '%s' "${LIVE:0:12}"; return 61; fi
  builtin printf "$@"
}'''
        self.assertEqual(self.call('if create_backup "$LIVE"; then exit 90; fi', fault), 61)
        self.assertEqual((self.store / '.manifest').read_text(), '')
        self.assertEqual(snapshot(self.dest), self.original)
        self.assertEqual(self.call('create_backup "$LIVE"'), 0)
        self.consume()

    def test_incompatible_saved_ancestor_refuses_without_following_live_link(self):
        folder = self.live / 'folder'
        folder.mkdir()
        (folder / 'config').write_bytes(b'certified nested original')
        self.assertEqual(self.call('create_backup "$LIVE/folder/config"'), 0)
        before = snapshot(self.store)
        shutil.rmtree(folder)
        external = self.base / 'external'
        external.mkdir()
        (external / 'config').write_bytes(b'external data')
        folder.symlink_to(external, target_is_directory=True)
        self.assertEqual(self.call('create_backup "$LIVE"'), 252)
        self.assertEqual(snapshot(self.store), before)
        self.assertEqual((external / 'config').read_bytes(), b'external data')

    def bind(self, source, target):
        subprocess.run(['mount', '--bind', str(source), str(target)], check=True, timeout=10)
        self.addCleanup(self.unmount, target)

    def unmount(self, target):
        if subprocess.run(['mountpoint', '-q', str(target)], timeout=10).returncode == 0:
            subprocess.run(['umount', str(target)], check=True, timeout=10)

    def mount_fixture(self):
        spine = self.live / 'state'
        spine.mkdir(mode=0o751)
        mount = spine / 'mount with space\\literal'
        mount.mkdir(mode=0o711)
        (mount / 'row').write_bytes(b'certified hidden bytes')
        (spine / 'sibling').write_bytes(b'certified sibling')
        os.link(self.live / 'config', spine / 'linked')
        external = self.base / 'external'
        external.mkdir(mode=0o705)
        (external / 'row').write_bytes(b'mounted bytes')
        self.original = snapshot(self.live)
        self.assertEqual(self.call('create_backup "$LIVE"'), 0)
        self.bind(external, mount)
        return spine, mount, external

    def assert_mounted(self, mount, external, before):
        self.assertEqual(subprocess.run(['mountpoint', '-q', str(mount)], timeout=10).returncode, 0)
        self.assertEqual(mount.stat().st_ino, external.stat().st_ino)
        self.assertEqual(snapshot(external), before)

    def test_exact_restore_empty_directory_and_metadata(self):
        self.assertEqual(self.call('create_backup "$LIVE/"'), 0)
        (self.live / '.old-only').write_bytes(b'old')
        self.live.chmod(0o777)
        (self.live / 'empty').rmdir()
        self.assertEqual(self.call('restore_backup'), 0)
        self.assertEqual(snapshot(self.live), self.original)
        self.assertFalse(self.store.exists())

    def test_nested_bind_restores_siblings_hardlinks_and_retains_whole_store(self):
        spine, mount, external = self.mount_fixture()
        saved, outside = snapshot(self.store), snapshot(external)
        manifest = (self.store / '.manifest').read_bytes()
        mounted_identity = (mount.stat().st_ino, mount.stat().st_mode, mount.stat().st_uid,
                            mount.stat().st_gid, mount.stat().st_mtime_ns)
        directories = [(self.live, self.dest), (spine, self.dest / 'state'),
                       (self.live / 'empty', self.dest / 'empty')]
        metadata = [(live, (saved.stat().st_mode, saved.stat().st_uid, saved.stat().st_gid,
                           saved.stat().st_mtime_ns)) for live, saved in directories]
        (self.live / 'config').write_bytes(b'update')
        (spine / '.old-only').write_bytes(b'discard')
        (spine / 'sibling').unlink()
        self.assertEqual(self.call('restore_backup'), 252)
        self.assertNotIn(b'OK Restored data', self.output)
        self.assertIn(str(mount).encode(), self.output)
        self.assertEqual((self.live / 'config').read_bytes(), b'original\x00config\n')
        self.assertEqual((spine / 'sibling').read_bytes(), b'certified sibling')
        self.assertFalse((spine / '.old-only').exists())
        self.assertEqual((spine / 'linked').stat().st_ino, (self.live / 'hardlink').stat().st_ino)
        self.assertEqual((self.live / 'config').stat().st_ino, (self.live / 'hardlink').stat().st_ino)
        self.assertEqual(snapshot(self.store), saved)
        self.assertEqual((self.store / '.manifest').read_bytes(), manifest)
        self.assertEqual((mount.stat().st_ino, mount.stat().st_mode, mount.stat().st_uid,
                          mount.stat().st_gid, mount.stat().st_mtime_ns), mounted_identity)
        for directory, expected in metadata:
            actual = directory.stat()
            self.assertEqual((actual.st_mode, actual.st_uid, actual.st_gid, actual.st_mtime_ns), expected)
        self.assert_mounted(mount, external, outside)
        self.assertEqual(self.call('restore_backup'), 252)
        self.assertEqual(snapshot(self.store), saved)
        self.unmount(mount)
        self.assertEqual(self.call('restore_backup'), 0)
        self.assertEqual(snapshot(self.live), self.original)
        self.assertFalse(self.store.exists())

    def test_mount_hiding_certified_file_and_independent_coverage(self):
        other = self.base / 'other'
        other.write_bytes(b'other original')
        self.assertEqual(self.call('create_backup "$LIVE/config" ' + shlex.quote(str(other))), 0)
        external = self.base / 'mounted-file'
        external.write_bytes(b'mounted file bytes')
        self.bind(external, self.live / 'config')
        saved = snapshot(self.store)
        other.write_bytes(b'changed')
        self.assertEqual(self.call('restore_backup'), 252)
        self.assertEqual(other.read_bytes(), b'other original')
        self.assertEqual(external.read_bytes(), b'mounted file bytes')
        self.assertEqual(snapshot(self.store), saved)

    def test_old_only_spine_keeps_metadata_and_conflicting_saved_shape_refuses(self):
        self.assertEqual(self.call('create_backup "$LIVE"'), 0)
        spine = self.live / 'old-only'
        spine.mkdir(mode=0o701)
        inner = spine / 'nested'
        inner.mkdir(mode=0o710)
        mount = inner / 'mounted'
        mount.mkdir()
        external = self.base / 'external'
        external.mkdir()
        (external / 'row').write_bytes(b'outside')
        self.bind(external, mount)
        (spine / 'discard').write_bytes(b'discard')
        os.utime(spine, ns=(123456789000000000, 223456789000000000))
        os.utime(inner, ns=(123456789000000001, 223456789000000001))
        before = spine.stat()
        inner_before = inner.stat()
        self.assertEqual(self.call('restore_backup'), 252)
        self.assertFalse((spine / 'discard').exists())
        after = spine.stat()
        self.assertEqual((after.st_ino, after.st_mode, after.st_mtime_ns),
                         (before.st_ino, before.st_mode, before.st_mtime_ns))
        self.assertEqual(inner.stat().st_mtime_ns, inner_before.st_mtime_ns)
        (self.dest / 'old-only').write_bytes(b'saved file cannot be a spine')
        live_before = snapshot(self.live)
        self.assertEqual(self.call('restore_backup'), 252)
        self.assertIn(str(spine).encode(), self.output)
        self.assertEqual(snapshot(self.live), live_before)

    def test_mount_introduced_at_pre_removal_and_pre_copy_boundaries(self):
        for boundary in ('_backup_remove_tree', '_backup_copy'):
            with self.subTest(boundary=boundary):
                self.assertEqual(self.call('create_backup "$LIVE"'), 0)
                outside = self.base / ('outside-' + boundary)
                outside.mkdir()
                (outside / 'sentinel').write_bytes(b'outside sentinel')
                # Wrap only a named boundary, then run the actual guard/operation.
                fault = '''eval "$(declare -f BOUNDARY | sed '1s/BOUNDARY/_original_boundary/')"
BOUNDARY() {
  if [[ "${!#}" == "$LIVE" ]]; then
    command mkdir -p "$LIVE"
    command mount --bind OUTSIDE "$LIVE"
  fi
  _original_boundary "$@"
}'''.replace('BOUNDARY', boundary).replace('OUTSIDE', shlex.quote(str(outside)))
                saved = snapshot(self.store)
                self.addCleanup(self.unmount, self.live)
                self.assertEqual(self.call('restore_backup', fault), 252)
                self.assertEqual((outside / 'sentinel').read_bytes(), b'outside sentinel')
                self.assertEqual(snapshot(self.store), saved)
                self.unmount(self.live)
                self.assertEqual(self.call('restore_backup'), 0)

    def test_store_mounts_refuse_inspection_copy_and_retirement(self):
        self.assertEqual(self.call('create_backup "$LIVE"'), 0)
        outside = self.base / 'outside'
        outside.mkdir()
        (outside / 'sentinel').write_bytes(b'never recurse here')
        saved, live = snapshot(self.store), snapshot(self.live)
        for target in (self.store, self.dest / 'empty'):
            with self.subTest(target=target):
                self.bind(outside, target)
                self.assertEqual(self.call('restore_backup'), 252)
                self.assertEqual(self.call('create_backup "$LIVE"'), 252)
                self.assertEqual((outside / 'sentinel').read_bytes(), b'never recurse here')
                self.assertEqual(snapshot(self.live), live)
                self.unmount(target)
                self.assertEqual(snapshot(self.store), saved)

    def test_preparation_mount_refuses_copy_and_relocation(self):
        self.assertEqual(self.call('create_backup "$LIVE/config"'), 0)
        saved = snapshot(self.store)
        outside = self.base / 'outside'
        outside.mkdir()
        (outside / 'sentinel').write_bytes(b'outside preparation')
        fault = '''mktemp() {
  local made
  made=$(command mktemp "$@") || return $?
  if [[ "$made" == *.prepare.* ]]; then
    command mkdir "$made/mounted"
    command mount --bind OUTSIDE "$made/mounted" || return $?
  fi
  printf '%s\\n' "$made"
}'''.replace('OUTSIDE', shlex.quote(str(outside)))
        self.assertEqual(self.call('create_backup "$LIVE"', fault), 252)
        self.assertEqual(snapshot(self.store), saved)
        self.assertEqual((outside / 'sentinel').read_bytes(), b'outside preparation')
        for preparation in self.base.glob('store.prepare.*'):
            self.unmount(preparation / 'mounted')

    def test_live_and_store_symlink_ancestors_refuse_restore(self):
        self.assertEqual(self.call('create_backup "$LIVE/config"'), 0)
        outside = self.base / 'outside'
        outside.mkdir()
        (outside / 'config').write_bytes(b'outside config')
        for target in (self.live, self.dest.parent):
            with self.subTest(target=target):
                displaced = target.with_name(target.name + '.displaced')
                target.rename(displaced)
                target.symlink_to(outside, target_is_directory=True)
                self.assertEqual(self.call('restore_backup'), 252)
                self.assertEqual((outside / 'config').read_bytes(), b'outside config')
                target.unlink()
                displaced.rename(target)
                self.assertEqual((self.dest / 'config').read_bytes(), b'original\x00config\n')

    def test_nested_source_mount_refuses_new_parent_and_extension(self):
        child = self.live / 'empty'
        outside = self.base / 'outside'
        outside.mkdir()
        (outside / 'row').write_bytes(b'outside')
        self.bind(outside, child)
        self.assertEqual(self.call('create_backup "$LIVE/empty"'), 0)
        self.assertNotIn(str(child), (self.store / '.manifest').read_text())
        self.assertEqual(self.call('create_backup "$LIVE"'), 252)
        self.assertFalse(self.dest.exists())
        self.assertEqual(self.call('create_backup "$LIVE/config"'), 0)
        saved = snapshot(self.store)
        self.assertEqual(self.call('create_backup "$LIVE"'), 252)
        self.assertEqual(snapshot(self.store), saved)

    def test_native_projection_copy_failure_retains_status_and_cold_retry(self):
        spine, mount, outside = self.mount_fixture()
        saved = snapshot(self.store)
        # Native cp reaches an incompatible destination; the wrapper returns cp's
        # own error, rather than supplying the restore implementation or a status.
        fault = '''cp() {
  if [[ "${!#}" == "$LIVE/" ]]; then
    command mkdir -p "$LIVE/config"
  fi
  command cp "$@"
}'''
        self.assertEqual(self.call('restore_backup', fault), 1)
        self.assertNotIn(b'OK Restored data', self.output)
        self.assertEqual(snapshot(self.store), saved)
        self.assertEqual((outside / 'row').read_bytes(), b'mounted bytes')
        self.unmount(mount)
        self.assertEqual(self.call('restore_backup'), 0)
        self.assertEqual(snapshot(self.live), self.original)
        self.assertFalse(self.store.exists())

    def test_mount_inventory_failure_and_malformed_input_precede_effects(self):
        self.assertEqual(self.call('create_backup "$LIVE"'), 0)
        saved, live = snapshot(self.store), snapshot(self.live)
        for fault, status in (('_backup_read_mountinfo() { return 63; }', 63),
                              ('_backup_read_mountinfo() { command cat /proc/self/mem; }', 1),
                              ("_backup_read_mountinfo() { printf 'not mountinfo\\n'; }", 252),
                              ("_backup_read_mountinfo() { :; }", 252)):
            with self.subTest(fault=fault):
                self.assertEqual(self.call('restore_backup', fault), status)
                self.assertIn(b'mount inventory', self.output)
                self.assertEqual(snapshot(self.store), saved)
                self.assertEqual(snapshot(self.live), live)

    def test_inventory_status_one_during_store_inspection_is_not_a_boolean(self):
        self.assertEqual(self.call('create_backup "$LIVE"'), 0)
        saved, live = snapshot(self.store), snapshot(self.live)
        fault = '''_backup_read_mountinfo() {
  if [[ " ${FUNCNAME[*]} " == *' _backup_has_unmanifested_objects '* ]]; then
    return 1
  fi
  command cat /proc/self/mountinfo
}'''
        self.assertEqual(self.call('restore_backup', fault), 1)
        self.assertEqual(snapshot(self.store), saved)
        self.assertEqual(snapshot(self.live), live)

    def test_changed_mount_plan_before_projection_publication(self):
        spine, mount, outside = self.mount_fixture()
        added = self.base / 'added-mount'
        added.mkdir()
        (added / 'sentinel').write_bytes(b'new mounted bytes')
        saved = snapshot(self.store)
        fault = '''eval "$(declare -f _backup_publish_projection | sed '1s/_backup_publish_projection/_original_publish/')"
_backup_publish_projection() {
  command mkdir "$LIVE/empty"
  command mount --bind OUTSIDE "$LIVE/empty" || return $?
  _original_publish "$@"
}'''.replace('OUTSIDE', shlex.quote(str(added)))
        self.addCleanup(self.unmount, self.live / 'empty')
        self.assertEqual(self.call('restore_backup', fault), 252)
        self.assertEqual((added / 'sentinel').read_bytes(), b'new mounted bytes')
        self.assertEqual((outside / 'row').read_bytes(), b'mounted bytes')
        self.assertEqual(snapshot(self.store), saved)

    def test_pre_copy_symlink_swap_never_follows_destination(self):
        self.assertEqual(self.call('create_backup "$LIVE"'), 0)
        outside = self.base / 'outside'
        outside.mkdir()
        (outside / 'sentinel').write_bytes(b'outside')
        saved = snapshot(self.store)
        fault = '''eval "$(declare -f _backup_copy | sed '1s/_backup_copy/_original_copy/')"
_backup_copy() {
  if [[ "${!#}" == "$LIVE" ]]; then command ln -s OUTSIDE "$LIVE"; fi
  _original_copy "$@"
}'''.replace('OUTSIDE', shlex.quote(str(outside)))
        self.assertEqual(self.call('restore_backup', fault), 252)
        self.assertEqual(list(outside.iterdir()), [outside / 'sentinel'])
        self.assertEqual((outside / 'sentinel').read_bytes(), b'outside')
        self.assertEqual(snapshot(self.store), saved)

    def test_mount_at_store_retirement_retains_certified_copy(self):
        self.assertEqual(self.call('create_backup "$LIVE"'), 0)
        outside = self.base / 'outside'
        outside.mkdir()
        (outside / 'row').write_bytes(b'outside retirement')
        saved = snapshot(self.store)
        fault = '''eval "$(declare -f _backup_remove_tree | sed '1s/_backup_remove_tree/_original_remove/')"
_backup_remove_tree() {
  if [[ "${!#}" == "$BACKUP_DIR" ]]; then
    command mount --bind OUTSIDE "$DEST/empty" || return $?
  fi
  _original_remove "$@"
}'''.replace('OUTSIDE', shlex.quote(str(outside)))
        self.addCleanup(self.unmount, self.dest / 'empty')
        self.assertEqual(self.call('restore_backup', fault), 252)
        self.assertNotIn(b'OK Restored data', self.output)
        self.assertEqual(snapshot(self.live), self.original)
        self.assertEqual((outside / 'row').read_bytes(), b'outside retirement')
        self.unmount(self.dest / 'empty')
        self.assertEqual(snapshot(self.store), saved)

    def test_projection_cleanup_mount_cannot_mask_producer_failure(self):
        self.mount_fixture()
        saved = snapshot(self.store)
        stages = self.base / 'stages with space'
        stages.mkdir()
        outside = self.base / 'cleanup-outside'
        outside.mkdir()
        (outside / 'row').write_bytes(b'outside cleanup')
        fault = '''TMPDIR=STAGES
cp() {
  command cp "$@" || return $?
  if [[ "${!#}" == */backup-restore.*/object ]]; then
    local parent="${!#}"
    parent=${parent%/object}
    command mkdir "$parent/mounted"
    command mount --bind OUTSIDE "$parent/mounted" || return $?
    return 67
  fi
}'''.replace('STAGES', shlex.quote(str(stages))).replace('OUTSIDE', shlex.quote(str(outside)))
        try:
            self.assertEqual(self.call('restore_backup', fault), 67)
            self.assertIn(b'stage retained', self.output)
            self.assertNotIn(b'OK Restored data', self.output)
            self.assertEqual(snapshot(self.store), saved)
            self.assertEqual((outside / 'row').read_bytes(), b'outside cleanup')
            self.assertTrue(list(stages.glob('backup-restore.*/object')))
        finally:
            for mounted in stages.glob('backup-restore.*/mounted'):
                self.unmount(mounted)

    def test_mount_on_projection_stage_refuses_before_copy(self):
        self.mount_fixture()
        stages = self.base / 'stages'
        stages.mkdir()
        outside = self.base / 'stage-outside'
        outside.mkdir()
        (outside / 'sentinel').write_bytes(b'outside stage')
        saved, live, external = snapshot(self.store), snapshot(self.live), snapshot(outside)
        fault = '''TMPDIR=STAGES
eval "$(declare -f _tools_stage_dir | sed '1s/_tools_stage_dir/_original_stage/')"
_tools_stage_dir() {
  local made
  made=$(_original_stage "$@") || return $?
  command mount --bind OUTSIDE "$made" || return $?
  printf '%s\\n' "$made"
}'''.replace('STAGES', shlex.quote(str(stages))).replace('OUTSIDE', shlex.quote(str(outside)))
        try:
            self.assertEqual(self.call('restore_backup', fault), 252)
            self.assertIn(b'stage retained', self.output)
            self.assertEqual(snapshot(self.store), saved)
            self.assertEqual(snapshot(self.live), live)
            self.assertEqual(snapshot(outside), external)
        finally:
            for mounted in stages.glob('backup-restore.*'):
                self.unmount(mounted)

    def test_named_path_mount_and_guard_helpers(self):
        self.assertEqual(self.call(r'''
_backup_validate_path "$LIVE/back\\slash with space"
_backup_check_parents / "${LIVE#/}/missing/leaf"
declare -A inventory=() protected=() spines=()
_backup_parse_mountinfo '1 0 0:1 / / rw - tmpfs tmpfs rw
2 1 0:1 / /data/mount\040with\134slash rw - tmpfs tmpfs rw
3 1 0:1 / /data/mount\040with\134slash/child rw - tmpfs tmpfs rw
4 1 0:1 / /database/not-a-descendant rw - tmpfs tmpfs rw
5 1 0:1 / /tab\011newline\012literal\134040 rw - tmpfs tmpfs rw' inventory
[[ ${inventory['/data/mount with\slash']+present} ]]
decoded=$'/tab\tnewline\nliteral\\040'
[[ ${inventory["$decoded"]+present} ]]
_backup_mount_paths /data inventory protected spines
[[ ${protected['/data/mount with\slash']+present} && ${spines[/data]+present} ]]
[[ ${#protected[@]} == 1 && ${#spines[@]} == 1 ]]
_backup_guard_tree "$LIVE"
_backup_check_directory "$LIVE"
_backup_separate_store "$BACKUP_DIR" "$LIVE"
_backup_mount_inventory inventory
_backup_check_mount_plan "$LIVE" inventory
'''), 0)
        for bad in ('/', 'relative', '/a/../b', '/a/./b', '/a//b', '/a\nb'):
            self.assertEqual(self.call('_backup_validate_path ' + shlex.quote(bad)), 252)
        for row in ('', '1 0 0:1 / /bad\\099 rw - tmpfs tmpfs rw', '1 0 0:1 / / rw',
                    '1 0 0:1 / /bad/../path rw - tmpfs tmpfs rw'):
            self.assertEqual(self.call('declare -A inventory=(); _backup_parse_mountinfo ' +
                                      shlex.quote(row) + ' inventory'), 252)

    def test_named_projection_and_filesystem_boundaries(self):
        spine, mount, outside = self.mount_fixture()
        saved = snapshot(self.store)
        stage = self.base / 'unit-projection'
        stage.mkdir()
        code = '''
_backup_admit_store "$BACKUP_DIR"
rows=$(_backup_read_manifest "$BACKUP_DIR/.manifest")
[[ $(_backup_has_unmanifested_objects "$BACKUP_DIR" "$rows") == 0 ]]
declare -A mounts=() protected=() spines=()
_backup_mount_inventory mounts
_backup_mount_paths "$LIVE" mounts protected spines
_backup_check_spines "$DEST" "$LIVE" spines
_backup_copy "$DEST" STAGE/object
_backup_prune_projection "$DEST" "$LIVE" STAGE/object protected spines
_backup_remove_siblings "$LIVE" "$LIVE" protected spines mounts
_backup_publish_projection STAGE/object "$LIVE" spines mounts
_backup_move STAGE/object STAGE/moved
_backup_remove_tree STAGE/moved
'''.replace('STAGE', shlex.quote(str(stage)))
        self.assertEqual(self.call(code), 0)
        self.assertEqual((spine / 'linked').stat().st_ino, (self.live / 'config').stat().st_ino)
        self.assertEqual((outside / 'row').read_bytes(), b'mounted bytes')
        self.assertEqual(snapshot(self.store), saved)
        self.assertEqual(list(stage.iterdir()), [])
        for helper in ('_backup_remove_tree', '_backup_copy', '_backup_move'):
            body = helper + ' "$LIVE"'
            if helper != '_backup_remove_tree':
                body += ' ' + shlex.quote(str(stage / 'refused'))
            self.assertEqual(self.call(body), 252)
        self.assertFalse((stage / 'refused').exists())

    def test_invalid_manifest_operand_is_rejected_before_any_restore(self):
        self.assertEqual(self.call('create_backup "$LIVE"'), 0)
        manifest = self.store / '.manifest'
        for row in (b'/', b'relative', str(self.live / '..' / 'outside').encode(), b'/bad\x00path'):
            manifest.write_bytes(str(self.live).encode() + b'\n' + row + b'\n')
            saved, live = snapshot(self.store), snapshot(self.live)
            self.assertEqual(self.call('restore_backup'), 252)
            self.assertEqual(snapshot(self.store), saved)
            self.assertEqual(snapshot(self.live), live)

    def test_live_parent_mount_at_full_removal_and_copy_owners(self):
        parent = self.base / 'live-parent'
        parent.mkdir()
        self.live = self.live.rename(parent / self.live.name)
        self.dest = Path(str(self.store) + '/files' + str(self.live))
        for boundary in ('_backup_remove_tree', '_backup_copy'):
            with self.subTest(boundary=boundary):
                self.assertEqual(self.call('create_backup "$LIVE"'), 0)
                external = self.base / ('external-parent-' + boundary)
                child = external / self.live.name
                child.mkdir(parents=True, mode=0o705)
                (child / 'config').write_bytes(b'external child, never restore here')
                (child / '.sentinel').write_bytes(b'external hidden bytes')
                before, saved = snapshot(external), snapshot(self.store)
                fault = '''eval "$(declare -f BOUNDARY | sed '1s/BOUNDARY/_original_boundary/')"
BOUNDARY() {
  if [[ "${!#}" == "$LIVE" ]]; then
    [[ "$1" == --mount-plan && "$3" == -- ]] || return 91
    command mount --bind EXTERNAL "${LIVE%/*}" || return $?
  fi
  _original_boundary "$@"
}'''.replace('BOUNDARY', boundary).replace('EXTERNAL', shlex.quote(str(external)))
                try:
                    self.assertEqual(self.call('restore_backup', fault), 252)
                    self.assertIn(b'mount boundary changed', self.output)
                    self.assertIn(str(parent).encode(), self.output)
                    self.assertNotIn(b'OK Restored data', self.output)
                    self.assertEqual(snapshot(external), before)
                    self.assertEqual(snapshot(self.store), saved)
                finally:
                    self.unmount(parent)
                self.assertEqual(snapshot(self.store), saved)
                self.assertEqual(self.call('restore_backup'), 0)
                self.assertEqual(snapshot(self.live), self.original)

    def test_store_parent_mount_at_retirement_remove_and_move_owners(self):
        for boundary in ('_backup_remove_tree', '_backup_move'):
            with self.subTest(boundary=boundary):
                parent = self.base / ('store-parent-' + boundary)
                parent.mkdir()
                self.store = parent / 'store'
                self.dest = Path(str(self.store) + '/files' + str(self.live))
                self.assertEqual(self.call('create_backup "$LIVE"'), 0)
                if boundary == '_backup_move':
                    (self.store / '.unknown').write_bytes(b'uncertified original')
                external = self.base / ('external-parent-' + boundary)
                (external / 'store').mkdir(parents=True, mode=0o711)
                (external / 'store' / '.manifest').write_bytes(b'external manifest')
                (external / 'store' / 'sentinel').write_bytes(b'external store, never retire')
                saved, before = snapshot(self.store), snapshot(external)
                fault = '''eval "$(declare -f BOUNDARY | sed '1s/BOUNDARY/_original_boundary/')"
BOUNDARY() {
  local first="$1"
  if [[ "$first" == --mount-plan ]]; then first="$4"; fi
  if [[ "$first" == "$BACKUP_DIR" ]]; then
    [[ "$1" == --mount-plan && "$3" == -- ]] || return 91
    command mount --bind EXTERNAL "${BACKUP_DIR%/*}" || return $?
  fi
  _original_boundary "$@"
}'''.replace('BOUNDARY', boundary).replace('EXTERNAL', shlex.quote(str(external)))
                try:
                    self.assertEqual(self.call('restore_backup', fault), 252)
                    self.assertIn(b'mount boundary changed', self.output)
                    self.assertIn(str(parent).encode(), self.output)
                    self.assertNotIn(b'OK Restored data', self.output)
                    self.assertEqual(snapshot(external), before)
                    self.assertEqual(snapshot(self.live), self.original)
                finally:
                    self.unmount(parent)
                self.assertEqual(snapshot(self.store), saved)

    def test_selective_sibling_owner_rechecks_its_parent_mount(self):
        spine, mount, mounted_data = self.mount_fixture()
        external = self.base / 'external-live-root'
        external.mkdir()
        (external / 'config').write_bytes(b'external ordinary sibling')
        saved, before, mounted_before = snapshot(self.store), snapshot(external), snapshot(mounted_data)
        fault = '''eval "$(declare -f _backup_remove_tree | sed '1s/_backup_remove_tree/_original_remove/')"
_backup_remove_tree() {
  if [[ "${!#}" == "$LIVE/config" ]]; then
    [[ "$1" == --mount-plan && "$3" == -- ]] || return 91
    command mount --bind EXTERNAL "$LIVE" || return $?
  fi
  _original_remove "$@"
}'''.replace('EXTERNAL', shlex.quote(str(external)))
        try:
            self.assertEqual(self.call('restore_backup', fault), 252)
            self.assertIn(b'mount boundary changed', self.output)
            self.assertNotIn(b'OK Restored data', self.output)
            self.assertEqual(snapshot(external), before)
            self.assertEqual(snapshot(self.store), saved)
            self.assertEqual(snapshot(mounted_data), mounted_before)
        finally:
            self.unmount(self.live)

    def test_projection_copy_owner_rechecks_certified_source_parent(self):
        parent = self.base / 'store-parent'
        parent.mkdir()
        self.store = parent / 'store'
        self.dest = Path(str(self.store) + '/files' + str(self.live))
        self.mount_fixture()
        external = self.base / 'external-store-parent'
        external_saved = external / self.dest.relative_to(parent)
        external_saved.mkdir(parents=True)
        (external_saved / 'config').write_bytes(b'foreign certified-source impostor')
        saved, before, live = snapshot(self.store), snapshot(external), snapshot(self.live)
        fault = '''eval "$(declare -f _backup_copy | sed '1s/_backup_copy/_original_copy/')"
_backup_copy() {
  if [[ "${!#}" == */backup-restore.*/object ]]; then
    [[ "$1" == --mount-plan && "$3" == -- ]] || return 91
    command mount --bind EXTERNAL "${BACKUP_DIR%/*}" || return $?
  fi
  _original_copy "$@"
}'''.replace('EXTERNAL', shlex.quote(str(external)))
        try:
            self.assertEqual(self.call('restore_backup', fault), 252)
            self.assertIn(b'mount boundary changed', self.output)
            self.assertNotIn(b'OK Restored data', self.output)
            self.assertEqual(snapshot(external), before)
            self.assertEqual(snapshot(self.live), live)
        finally:
            self.unmount(parent)
        self.assertEqual(snapshot(self.store), saved)

    def test_staging_roots_keep_only_safe_candidates(self):
        # Nothing is written here: only names and existing ancestors are checked.
        select = 'declare -a roots=(); _backup_safe_stage_roots roots '
        for tmpdir, coverage, store, expected in (
                ('', '/srv/app', '/srv/store', '/var/tmp /opt'),
                ('', '/opt', '/srv/store', '/var/tmp'),
                ('', '/srv/app', '/opt', '/var/tmp'),
                ('', '/var', '/srv/store', '/opt'),
                ('', '/opt/app', '/opt/store', '/var/tmp /opt'),
                ('/srv/scratch', '/opt', '/srv/store', '/srv/scratch')):
            with self.subTest(tmpdir=tmpdir, coverage=coverage, store=store):
                self.assertEqual(self.call(f'TMPDIR={tmpdir}\n{select}{coverage} {store}\n[[ "${{roots[*]}}" == "{expected}" ]]'), 0)
        for tmpdir, coverage, store in (('', '/opt', '/var'), ('/opt/scratch', '/opt', '/srv/store'),
                                        ('/srv/store/scratch', '/opt', '/srv/store')):
            with self.subTest(tmpdir=tmpdir, coverage=coverage, store=store):
                self.assertEqual(self.call(f'TMPDIR={tmpdir}\n{select}{coverage} {store}'), 252)
                self.assertIn(b'No backup staging root outside', self.output)

    def test_partial_restore_of_opt_stages_in_var_tmp(self):
        # /opt is a real staging candidate, so this runs in a small private root.
        root = self.base / 'root'
        for name in ('usr', 'proc', 'dev', 'tmp', 'var/tmp', 'source', 'external', 'opt/app/data'):
            (root / name).mkdir(parents=True)
        for name in ('bin', 'sbin', 'lib', 'lib64'):
            (root / name).symlink_to('usr/' + name)
        (root / 'dev/fd').symlink_to('/proc/self/fd')
        (root / 'dev/null').touch()  # a plain file is enough for discarded output
        shutil.copy(ROOT / 'misc/tools.func', root / 'source/tools.func')
        self.bind(root, root)  # findmnt needs a mount to report for /var/tmp
        self.bind('/usr', root / 'usr')
        self.bind('/proc', root / 'proc')
        config, external = root / 'opt/app/config', root / 'external'
        config.write_bytes(b'original')
        (external / 'row').write_bytes(b'mounted bytes')

        def run(body):
            code = '''set -euo pipefail
source /source/tools.func
msg_info() { :; }; msg_ok() { :; }
msg_warn() { printf 'WARN %s\n' "$*" >&2; }; msg_error() { printf 'ERROR %s\n' "$*" >&2; }
''' + body
            result = subprocess.run(['chroot', str(root), '/bin/bash', '-c', code], capture_output=True, timeout=20,
                                    env=dict(PATH='/usr/sbin:/usr/bin', HOME='/', LC_ALL='C', BACKUP_DIR='/store', NSAPP='app'))
            self.output = result.stdout + result.stderr
            return result.returncode

        self.assertEqual(run('create_backup /opt'), 0, self.output)
        self.bind(external, root / 'opt/app/data')
        saved = snapshot(root / 'store')
        config.write_bytes(b'changed by the update')
        self.assertEqual(run('TMPDIR=/opt; restore_backup'), 252)
        self.assertIn(b'No backup staging root outside', self.output)
        self.assertEqual(config.read_bytes(), b'changed by the update')
        # /var/tmp can be a folder inside the restored tree under another name.
        (root / 'opt/scratch').mkdir()
        self.bind(root / 'opt/scratch', root / 'var/tmp')
        self.assertEqual(run('restore_backup'), 252)
        self.assertIn(b'No backup staging root outside', self.output)
        self.assertEqual(config.read_bytes(), b'changed by the update')
        self.unmount(root / 'var/tmp')
        (root / 'opt/scratch').rmdir()
        # A live mount keeps the restore partial, but its siblings come back.
        self.assertEqual(run('restore_backup'), 252)
        self.assertIn(b'Backup restore incomplete', self.output)
        self.assertEqual(config.read_bytes(), b'original')
        self.assertEqual((external / 'row').read_bytes(), b'mounted bytes')
        self.assertEqual(snapshot(root / 'store'), saved)
        self.assertEqual(list((root / 'var/tmp').iterdir()), [])

    def test_mutation_mount_plan_option_contract_and_native_status(self):
        self.assertEqual(self.call('''
declare -A observed=()
declare -a operands=()
selected=unset
_backup_mount_inventory observed
_backup_mutation_arguments selected operands --mount-plan observed -- "$LIVE/config" "$LIVE/copied" -p
[[ "$selected" == observed && ${#operands[@]} == 3 && "${operands[2]}" == -p ]]
_backup_mutation_arguments selected operands "$LIVE/config" "$LIVE/copied"
[[ -z "$selected" && ${#operands[@]} == 2 ]]
_backup_copy --mount-plan observed -- "$LIVE/config" "$LIVE/copied"
_backup_copy --mount-plan observed -- "$LIVE/config" "$LIVE/copied" -p
_backup_move --mount-plan observed -- "$LIVE/copied" "$LIVE/moved"
_backup_remove_tree --mount-plan observed -- "$LIVE/moved" "$LIVE/missing"
[[ ! -e "$LIVE/moved" ]]
'''), 0)
        for args in ('--mount-plan', '--mount-plan missing -- "$LIVE/config"',
                     '--mount-plan observed "$LIVE/config"',
                     '--mount-plan "bad[name]" -- "$LIVE/config"',
                     '--mount-plan scalar -- "$LIVE/config"'):
            with self.subTest(args=args):
                before = snapshot(self.live)
                self.assertEqual(self.call('declare -A observed=(); scalar=value; _backup_remove_tree ' + args), 252)
                self.assertEqual(snapshot(self.live), before)
        for helper, command, operands in (
                ('_backup_remove_tree', 'rm', '"$LIVE/config"'),
                ('_backup_copy', 'cp', '"$LIVE/config" "$LIVE/copied"'),
                ('_backup_move', 'mv', '"$LIVE/config" "$LIVE/moved"')):
            with self.subTest(helper=helper):
                body = 'declare -A observed=(); _backup_mount_inventory observed; ' + helper
                self.assertEqual(self.call(body + ' --mount-plan observed -- ' + operands,
                                           command + '() { return 73; }'), 73)


result = unittest.TextTestRunner(verbosity=2).run(unittest.defaultTestLoader.loadTestsFromTestCase(BackupOutcomes))
print('BACKUP_OUTCOMES cases=%s failures=%s errors=%s; native filesystem, labeled command fault injection; evidence=%s' %
      (result.testsRun, len(result.failures), len(result.errors), WORK), flush=True)
raise SystemExit(0 if result.wasSuccessful() else 1)
PY
