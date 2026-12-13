import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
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

    def run_dir(self):
        temp = tempfile.TemporaryDirectory(prefix='hanq-session-', dir='/private/tmp')
        self.addCleanup(temp.cleanup)
        session = Path(temp.name)
        (session / 'result.json').write_bytes(b'{"exitCode": 0}\n')
        return session

    def automatic(self, payload, lane='normal', finish=True, check=lambda: None):
        session = self.run_dir()
        with patch.dict(os.environ, {backups.OWNER: str(session)}):
            self.build(payload, lane)
        if finish:
            with patch.object(backups, 'reproducible', return_value=True):
                return backups.finish(session, check)
        return session

    def history(self, lane='normal'):
        return [(backups.app_path(self.base, row) / 'program').read_bytes()
                for row in self.state()['history']
                if row['status'] != 'retired' and row['lane'] == lane]

    def test_last_two_distinct_per_output(self):
        for lane in ('normal', 'candidate'):
            for i in range(5):
                results = self.automatic(str(i).encode(), lane)
            self.assertEqual(results[-1]['reason'], 'retired')
            self.assertEqual(self.history(lane), [b'2', b'3'])
        self.assertEqual(self.history(), [b'2', b'3'])
        self.assertEqual(len(list(self.base.glob('*.app'))), 4)

    def test_pending_or_failed_owner_does_not_expire_old_apps(self):
        for n in range(3):
            self.automatic(bytes([n]))
        pending = self.automatic(b'failed', finish=False)
        self.assertEqual(len(self.history()), 3)
        with self.assertRaisesRegex(ValueError, 'logs'):
            backups.finish(pending, lambda: self.fail_verification())
        self.assertEqual(len(self.history()), 3)
        for n in range(4, 7):
            self.automatic(bytes([n]))
        self.assertIn(b'failed', self.history())
        self.assertFalse(backups.finish(pending, self.noop))

    @staticmethod
    def noop():
        return None

    @staticmethod
    def fail_verification():
        raise ValueError('logs changed')

    def test_pin_and_keep_are_not_counted_against_rollback_copies(self):
        self.automatic(b'pinned')
        backups.pin('normal', self.state()['current']['normal']['id'])
        self.build(b'keep')
        for n in range(5):
            self.automatic(bytes([n]))
        self.assertEqual(self.history(), [b'pinned', b'keep', b'\x02', b'\x03'])
        (self.base / 'KEEP').touch()
        self.automatic(b'five')
        self.assertEqual(len(self.history()), 5)

    def test_changed_or_missing_recent_bundle_blocks_removal(self):
        for n in range(3):
            self.automatic(bytes([n]))
        recent = backups.app_path(self.base, self.state()['history'][-1])
        (recent / 'unknown').write_bytes(b'keep me')
        self.automatic(b'3')
        self.assertEqual(len(self.history()), 3)
        self.assertEqual((recent / 'unknown').read_bytes(), b'keep me')

    def test_failed_process_check_and_late_keep(self):
        for n in range(3):
            self.automatic(bytes([n]))
        session = self.automatic(b'new', finish=False)
        with patch.object(backups, 'reproducible', return_value=True):
            backups.idle.side_effect = ValueError('in use')
            with self.assertRaisesRegex(ValueError, 'in use'):
                backups.finish(session, self.noop)
            backups.idle.side_effect = None
            session = self.automatic(b'next', finish=False)
            backups.idle.side_effect = lambda path: (self.base / 'KEEP').touch()
            with self.assertRaisesRegex(ValueError, 'changed'):
                backups.finish(session, self.noop)
        self.assertEqual(len(self.history()), 4)

    def test_hold_signed_or_dirty_and_keep_identical(self):
        for field, value in [('adhoc', False), ('commit', 'a' * 40)]:
            with patch.object(backups, 'inspect',
                              lambda app: dict(fake_inspect(app), **{field: value})):
                self.automatic(field.encode())
                self.assertEqual(self.state()['current']['normal']['status'], 'hold')
        self.automatic(b'v')
        self.build(b'v')
        self.assertEqual(self.state()['current']['normal']['status'], 'hold')

    def test_dry_run_does_not_modify_history(self):
        for i in range(3):
            self.automatic(bytes([i]))
        self.automatic(b'pending', finish=False)
        before = self.state()
        with backups.registry(shared=True) as (base, data):
            self.assertEqual(len(list(backups.decisions(base, data, 'normal'))), 3)
        self.assertEqual(before, self.state())
        self.assertEqual(len(self.history()), 3)

    def test_unavailable_source_is_protected(self):
        for i in range(3):
            self.automatic(bytes([i]))
        session = self.automatic(b'next', finish=False)
        with patch.object(backups, 'reproducible', return_value=False):
            report = backups.finish(session, self.noop)
        self.assertEqual(report[0]['reason'], 'changed-or-source-unavailable')
        self.assertEqual(len(self.history()), 3)

    def test_record_cannot_redirect_unlink(self):
        for i in range(3):
            self.automatic(bytes([i]))
        session = self.automatic(b'pending', finish=False)
        state = self.state()
        state['history'][0]['id'] = '../../../../build/HanQ'
        backups.write(self.base / 'index.json', state)
        with patch.object(backups, 'reproducible', return_value=True), \
                self.assertRaisesRegex(ValueError, 'Invalid backup'):
            backups.finish(session, self.noop)
        self.assertEqual(len(list(self.base.glob('*.app'))), 3)
        self.assertEqual((self.output / 'program').read_bytes(), b'pending')

    def test_replaced_file_does_not_get_unlinked(self):
        folder = self.root / 'managed.app'
        fixture(folder)
        _, stats = backups.bundle(folder)
        (folder / 'program').write_bytes(b'changed')
        with self.assertRaisesRegex(ValueError, 'Replaced file'):
            backups.unlink_bundle(folder, stats)
        self.assertEqual((folder / 'program').read_bytes(), b'changed')

    def test_interrupted_identical_retest_is_never_aged_out(self):
        self.automatic(b'original')
        original = self.output.stat().st_ino
        session = self.automatic(b'original', finish=False)
        self.assertEqual(self.output.stat().st_ino, original)
        self.assertEqual(self.state()['current']['normal']['status'], 'pending')
        self.assertNotIn('proof', self.state()['current']['normal'])
        self.assertEqual(self.history(), [])
        shutil.rmtree(self.stage / 'HanQ.app')
        for i in range(4):
            self.automatic(bytes([i]))
        self.assertIn(b'original', self.history())
        self.assertFalse(backups.finish(session, self.noop))

    def test_identical_retest_keeps_id_and_requires_its_own_proof(self):
        self.automatic(b'original')
        original = self.state()['current']['normal']
        self.automatic(b'original')
        latest = self.state()['current']['normal']
        self.assertEqual(latest['status'], 'verified')
        self.assertNotEqual(original['owner'], latest['owner'])
        self.assertEqual(original['app'], latest['app'])
        self.assertEqual(original['id'], latest['id'])
        self.assertEqual(self.history(), [])

    def test_protect_release_or_changed_inputs_even_with_matching_source_commit(self):
        def git(*args):
            return subprocess.check_output(['git', '-c', 'user.name=Fixture',
                                            '-c', 'user.email=fixture@example.invalid',
                                            '-c', 'commit.gpgsign=false', *args],
                                           cwd=self.root, text=True).strip()

        git('init', '-q')
        inputs = {}
        for name in ('scripts/app_backups.py', 'version.env', 'Sources/HanQ/main.swift'):
            src = self.root / name
            src.parent.mkdir(parents=True, exist_ok=True)
            src.write_bytes(name.encode())
            inputs[name] = hashlib.sha256(src.read_bytes()).hexdigest()
        git('add', '--', *inputs)
        git('commit', '-qm', 'test: record fixture inputs')
        app = dict(commit=git('rev-parse', 'HEAD'))
        folder = self.output / 'Contents/Resources'
        folder.mkdir(parents=True)
        manifest = folder / 'HanQBuild.json'
        manifest.write_text(json.dumps(dict(sourceSHA256=inputs)))
        self.assertTrue(backups.reproducible(self.output, app))
        manifest.write_text(json.dumps(dict(sourceSHA256=dict(inputs, extra='0' * 64))))
        self.assertFalse(backups.reproducible(self.output, app))
        manifest.write_text(json.dumps(dict(sourceSHA256=inputs)))
        git('tag', 'local-fixture-release')
        self.assertFalse(backups.reproducible(self.output, app))

    def test_late_source_change_retains_all(self):
        for i in range(3):
            self.automatic(bytes([i]))
        session = self.automatic(b'latest', finish=False)
        with patch.object(backups, 'reproducible', side_effect=[True, True, True, False]), \
                self.assertRaisesRegex(ValueError, 'changed'):
            backups.finish(session, self.noop)
        self.assertEqual(len(self.history()), 3)
