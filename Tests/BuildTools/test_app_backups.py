import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'scripts'))
import app_backups as backups

COMMIT = '0' * 40


def fixture(path, payload=b'1'):
    path.mkdir()
    (path / 'program').write_bytes(payload)
    (path / 'link').symlink_to('program')


def fake_inspect(path):
    info, _ = backups.bundle(path)
    return dict(**info, adhoc=True, development=False, commit=COMMIT, build='11')


class BackupTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix='hanq-backups-', dir='/private/tmp')
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.stage = self.root / '.build/hanq/stage.example'
        self.stage.mkdir(mode=0o700, parents=True)
        for rel in backups.OUTPUTS.values():
            (self.root / rel).parent.mkdir(exist_ok=True, parents=True)
        self.output = self.root / backups.OUTPUTS['normal']
        self.base = self.root / backups.BASE
        for obj in (patch.object(backups, 'ROOT', self.root),
                    patch.object(backups, 'idle'), patch.object(backups, 'inspect', fake_inspect),
                    patch.object(backups, 'clean_source', return_value=COMMIT),
                    patch.dict(os.environ, {}, clear=True)):
            obj.start()
            self.addCleanup(obj.stop)

    def build(self, value, lane='normal'):
        backups.prepare(self.stage, lane)
        fixture(self.stage / 'HanQ.app', value)
        backups.publish(self.stage, lane)

    def state(self):
        return backups.read(self.base / 'index.json')

    def test_same_bundle_preserves_inode_and_history(self):
        self.build(b'payload')
        first = self.state()
        inode = self.output.stat().st_ino
        self.build(b'payload')
        self.assertEqual(self.state(), first)
        self.assertEqual(self.output.stat().st_ino, inode)
        self.assertFalse(list(self.base.glob('*.app')))

    def test_same_version_and_commit_different_program_or_mode(self):
        self.build(b'v1')
        self.build(b'v2')
        backups.prepare(self.stage, 'normal')
        fixture(self.stage / 'HanQ.app', b'v2')
        (self.stage / 'HanQ.app/program').chmod(0o700)
        backups.publish(self.stage, 'normal')
        rows = self.state()['history']
        self.assertEqual(len(rows), 2)
        for row, expected in zip(rows, (b'v1', b'v2')):
            self.assertEqual((backups.app_path(self.base, row) / 'program').read_bytes(), expected)

    def test_previous_unmanaged_and_legacy_directory_untouched(self):
        fixture(self.output)
        legacy = self.base.parent / 'old.app'
        legacy.parent.mkdir(exist_ok=True, parents=True)
        fixture(legacy)
        self.build(b'new')
        self.assertEqual(self.state()['history'][0]['reason'], 'unmanaged-or-changed')
        self.assertEqual((legacy / 'program').read_bytes(), b'1')

    def test_rollback_on_publish_or_receipt_failure(self):
        self.build(b'old')
        prior = self.state()
        backups.prepare(self.stage, 'normal')
        fixture(self.stage / 'HanQ.app', b'new')
        rename = os.rename

        def fail_new(src, dest):
            if src == self.stage / 'HanQ.app':
                raise OSError('swap failed')
            rename(src, dest)

        for obj in (patch.object(backups.os, 'rename', fail_new),
                    patch.object(backups, 'write', side_effect=OSError('full'))):
            with obj, self.assertRaises(OSError):
                backups.publish(self.stage, 'normal')
            self.assertEqual(self.state(), prior)
            self.assertEqual(fake_inspect(self.output), prior['current']['normal']['app'])

    def test_concurrent_change_does_not_displace_new_output(self):
        self.build(b'1')
        other = self.stage.with_name('stage.other')
        other.mkdir()
        backups.prepare(other, 'normal')
        fixture(other / 'HanQ.app', b'2')
        self.build(b'3')
        with self.assertRaisesRegex(ValueError, 'Output changed'):
            backups.publish(other, 'normal')
        self.assertEqual((self.output / 'program').read_bytes(), b'3')
        with backups.registry(), self.assertRaises(BlockingIOError):
            backups.prepare(other, 'normal')

    def test_link_hardlink_and_changed_parent(self):
        fixture(self.output)
        (self.output / 'extra').symlink_to('missing')
        with self.assertRaises(OSError):
            backups.prepare(self.stage, 'normal')
        (self.output / 'extra').unlink()
        os.link(self.output / 'program', self.output / 'copy')
        with self.assertRaises(ValueError):
            backups.prepare(self.stage, 'normal')
        (self.output / 'copy').unlink()
        self.base.rename(self.root / 'old')
        self.base.symlink_to(self.root / 'old')
        with self.assertRaises(ValueError):
            backups.prepare(self.stage, 'normal')

    def test_in_use_or_unknown_state_stops_swap(self):
        self.build(b'1')
        backups.idle.side_effect = ValueError('busy')
        with self.assertRaisesRegex(ValueError, 'busy'):
            self.build(b'2')
        self.assertEqual((self.output / 'program').read_bytes(), b'1')
        self.assertFalse(self.state()['history'])
