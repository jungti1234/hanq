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


if __name__ == '__main__':
    unittest.main()
