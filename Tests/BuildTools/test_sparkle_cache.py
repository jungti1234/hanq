import concurrent.futures
import hashlib
import os
from pathlib import Path
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'scripts'))
import sparkle_cache as cache


class ArchiveTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(dir='/private/tmp')
        self.addCleanup(temp.cleanup)
        self.path = Path(temp.name)
        self.store = self.path / 'private cache'
        self.local = self.path / 'legacy.tar.xz'
        self.content = b'known test archive'
        self.configure(patch.dict(os.environ, HANQ_SPARKLE_CACHE=str(self.store), HANQ_SPARKLE_OFFLINE='1'))
        self.configure(patch.object(cache, 'LOCAL', self.local))
        self.configure(patch.object(cache, 'payload', lambda root, path: path))
        self.configure(patch.object(cache, 'SHA256', hashlib.sha256(self.content).hexdigest()))

    def configure(self, change):
        self.addCleanup(change.stop)
        return change.start()

    def test_offline_import_and_hit(self):
        self.local.write_bytes(self.content)
        path = cache.prepare()
        self.assertEqual(path.read_bytes(), self.content)
        self.assertIn(cache.SHA256, path.parent.name)
        self.assertNotEqual(path.stat().st_ino, self.local.stat().st_ino)
        self.local.unlink()
        self.assertEqual(cache.prepare(), path)
        path.write_bytes(b'bad')
        with self.assertRaisesRegex(ValueError, 'checksum'):
            cache.prepare()
        self.assertEqual(path.read_bytes(), b'bad')

    def test_new_version_and_hash_have_separate_namespaces(self):
        self.local.write_bytes(self.content)
        first = cache.prepare()
        with patch.object(cache, 'VERSION', 'test-next-version'):
            self.assertNotEqual(first.parent, cache.prepare().parent)
        with patch.object(cache, 'SHA256', '0' * 64):
            self.assertNotEqual(first.parent, cache.store())
            with self.assertRaises(ValueError):
                cache.prepare()
        self.assertEqual(first.read_bytes(), self.content)

    def test_no_unverified_publish(self):
        with self.assertRaisesRegex(ValueError, 'offline'):
            cache.prepare()
        self.local.write_bytes(b'bad')
        with self.assertRaisesRegex(ValueError, 'checksum'):
            cache.prepare()
        self.assertFalse(list(self.store.rglob(cache.NAME)))
        self.assertEqual(self.local.read_bytes(), b'bad')

    def test_competing_downloads(self):
        calls = []

        def download(target):
            calls.append(target)
            target.write_bytes(self.content)
            time.sleep(.05)
        self.configure(patch.object(cache, 'download', download))
        with concurrent.futures.ThreadPoolExecutor(6) as pool:
            paths = list(pool.map(lambda _: cache.prepare(), range(6)))
        self.assertEqual(len(calls), 1)
        self.assertEqual(len(set(paths)), 1)
        self.assertEqual(paths[0].read_bytes(), self.content)

    def test_download_failure_does_not_publish(self):
        def partial(target):
            target.write_bytes(b'partial')
            raise OSError('interrupted')
        self.configure(patch.object(cache, 'download', partial))
        with self.assertRaises(OSError):
            cache.prepare()
        self.assertFalse(list(self.store.rglob(cache.NAME)))

    def test_refuse_symlinks_and_unowned_workspace(self):
        self.store.symlink_to(self.path / 'missing')
        with self.assertRaises(ValueError):
            cache.prepare()
        self.assertFalse((self.path / 'missing').exists())
        self.store.unlink()
        self.store.mkdir(mode=0o700)
        self.store.chmod(0o755)
        with self.assertRaises(ValueError):
            cache.prepare()
        self.store.chmod(0o700)
        (cache.store() / 'lock').symlink_to(self.path / 'missing')
        with self.assertRaises(OSError):
            cache.prepare()
        self.assertFalse((self.path / 'missing').exists())


class PayloadTests(unittest.TestCase):
    def setUp(self):
        import io
        import tarfile
        temp = tempfile.TemporaryDirectory(dir='/private/tmp')
        self.addCleanup(temp.cleanup)
        self.path = Path(temp.name)
        self.source = self.path / 'fixture.tar.xz'
        with tarfile.open(self.source, 'w:xz') as f:
            for name in ['Sparkle.framework/real', 'LICENSE', 'bin/sign_update',
                         'bin/generate_keys', 'bin/generate_appcast']:
                entry = tarfile.TarInfo(name)
                entry.mode = 0o755 if name.startswith('bin/') else 0o644
                entry.size = 4
                f.addfile(entry, io.BytesIO(b'data'))
            link = tarfile.TarInfo('Sparkle.framework/link')
            link.type = tarfile.SYMTYPE
            link.mode = 0o755
            link.linkname = 'real'
            f.addfile(link)
        self.prepared = cache.payload(self.path, self.source)

    def test_reject_changed_bytes_mode_link_and_missing_or_added_file(self):
        self.assertEqual(self.prepared, cache.payload(self.path, self.source))
        license = self.prepared / 'LICENSE'
        mode = license.stat().st_mode & 0o777
        for filename, change in [
            ('LICENSE', lambda p: p.write_bytes(b'edit')),
            ('LICENSE', lambda p: p.chmod(0o400)),
            ('LICENSE', lambda p: p.unlink()),
            ('extra', lambda p: p.touch()),
            ('Sparkle.framework/link', lambda p: (p.unlink(), p.symlink_to('other')))
        ]:
            with self.subTest(filename=filename):
                path = self.prepared / filename
                change(path)
                with self.assertRaises(ValueError):
                    cache.payload(self.path, self.source)
                if filename == 'LICENSE':
                    license.touch(exist_ok=True)
                    license.chmod(mode)
                    license.write_bytes(b'data')
                else:
                    path.unlink()

    def test_payload_symlink_does_not_redirect_or_replace(self):
        self.prepared.rename(self.path / 'other')
        self.prepared.symlink_to('other')
        with self.assertRaises(ValueError):
            cache.payload(self.path, self.source)
        self.assertTrue(self.prepared.is_symlink())

    def test_interrupted_extract_never_publishes(self):
        self.prepared.rename(self.path / 'old')
        with patch.object(cache.subprocess, 'run', side_effect=OSError('interrupted')):
            with self.assertRaises(OSError):
                cache.payload(self.path, self.source)
        self.assertFalse(self.prepared.exists())
        self.assertTrue((self.path / 'old/LICENSE').is_file())


if __name__ == '__main__':
    unittest.main()
