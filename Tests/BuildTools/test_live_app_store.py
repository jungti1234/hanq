import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'scripts'))
import live_app_store as store


class ArchiveTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.store = store.Store(self.root)
        self.apps = [self.root / name / 'HanQ.app' for name in ('original', 'signed')]
        for i, app in enumerate(self.apps):
            for name in store.SIGNATURE_FILES:
                f = app / name
                f.parent.mkdir(parents=True, exist_ok=True)
                f.write_bytes(b'code' * 4096 + (b'cert' if i else b'adhoc'))
            (app / 'alias').symlink_to('Contents')
            (app / 'resource').write_bytes(b'same')

    def test_byte_exact_patch_both_lengths(self):
        for a, b in (self.apps, self.apps[::-1]):
            diff = store.delta(a, b)
            self.assertEqual(list(diff[store.SIGNATURE_FILES[0]]['blocks']), ['16384'])
            old = store.backup.bundle(b)[0]['digest']
            back = store.delta(b, a)
            store.apply_delta(b, json.loads(json.dumps(diff)))
            self.assertEqual(store.backup.bundle(b)[0]['digest'], store.backup.bundle(a)[0]['digest'])
            store.apply_delta(b, back)
            self.assertEqual(store.backup.bundle(b)[0]['digest'], old)

    def test_paths_and_ranges(self):
        for field in ('../other', '/tmp/file', 'Contents/Info.plist'):
            with self.assertRaises(ValueError):
                store.apply_delta(self.apps[0], {field: {}})
        for offset in ['-1', '8', '1000000']:
            diff = store.delta(*self.apps)
            diff[store.SIGNATURE_FILES[0]]['blocks'] = {offset: 'AA=='}
            with self.assertRaises(ValueError):
                store.apply_delta(self.apps[1], diff)

    def test_changed_resource(self):
        (self.apps[1] / 'resource').write_bytes(b'changed')
        self.assertNotEqual(*(store.shape(p) for p in self.apps))

    def test_external_link_and_hard_link(self):
        a, b = self.apps
        exe = b / store.SIGNATURE_FILES[0]
        diff = store.delta(a, b)
        exe.unlink()
        exe.symlink_to(a / store.SIGNATURE_FILES[0])
        with self.assertRaises(ValueError):
            store.apply_delta(b, diff)
        exe.unlink()
        os.link(a / store.SIGNATURE_FILES[0], exe)
        with self.assertRaises(ValueError):
            store.apply_delta(b, diff)

    def test_wrong_archive_or_occupied_folder(self):
        dest = self.root / 'out'
        dest.mkdir(mode=0o700)
        z = self.root / 'app.zip'
        with zipfile.ZipFile(z, 'w') as f:
            f.writestr('HanQ.app/../../out', b'no')
        with self.assertRaises(ValueError):
            store.extract(z, '0' * 64, dest, {})
        with self.assertRaises(ValueError):
            store.extract(z, store.fingerprint(z), dest, {})
        (dest / 'user').touch()
        with self.assertRaises(ValueError):
            store.extract(z, store.fingerprint(z), dest, {})

    def test_one_zip_two_checks_and_tampering(self):
        def inspect(app):
            info = store.backup.bundle(app)[0]
            ad_hoc = (app / store.SIGNATURE_FILES[0]).read_bytes().endswith(b'adhoc')
            return dict(info, build='1', adhoc=ad_hoc)
        sig = dict(mode='self-signed', certificateSHA1='cert', designatedRequirement='test')
        with patch.object(store.backup, 'inspect', inspect), patch.object(store, 'signature', return_value=sig), \
                patch.object(store, 'stripped', return_value='same'):
            pair = self.store.save(*self.apps)
            self.assertEqual(pair, self.store.save(*self.apps))
            self.assertEqual(len(list(self.root.glob('*.zip'))), 1)
            self.store.patch(pair).write_bytes(b'{}')
            with self.assertRaises(ValueError):
                self.store.check(pair)
            with self.assertRaises(ValueError):
                self.store.save(*self.apps)

    def test_different_code(self):
        with patch.object(store.backup, 'inspect', side_effect=[dict(adhoc=True), dict(adhoc=False)]), \
                patch.object(store, 'signature', return_value=dict(mode='self-signed', certificateSHA1='abc',
                                                                  designatedRequirement='test')), \
                patch.object(store, 'stripped', side_effect=['before', 'after']):
            with self.assertRaisesRegex(ValueError, 'executable changed'):
                self.store.save(*self.apps)

    def test_lock_and_traversal(self):
        with self.store.lock(), self.assertRaises(BlockingIOError), self.store.lock():
            self.fail()
        for value in ('../key', '0'*63, '0'*65):
            with self.assertRaises(ValueError):
                self.store.read(value)
