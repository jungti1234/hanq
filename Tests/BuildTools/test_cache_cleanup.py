import json
from pathlib import Path
import subprocess
import tempfile
import time
import unittest
from unittest.mock import patch

from test_compiler_session import finish, launch, session


def trial(script='', code=0, keep=False):
    setup = '''
set -eu
cd "$HANQ_MODULE_CACHE"
touch modules.timestamp
echo output
echo diagnostic >&2
'''
    return finish(launch('bash', '-c', setup + script,
                         options=('--keep' if keep else '--final',)), code)


class CleanupTests(unittest.TestCase):
    def setUp(self):
        fixture = tempfile.TemporaryDirectory(dir='/private/tmp')
        self.addCleanup(fixture.cleanup)
        root = patch.object(session, 'TMP', Path(fixture.name))
        self.addCleanup(root.stop)
        root.start()

    def test_success_preserves_evidence(self):
        path, out, err = trial()
        self.assertEqual(out, 'output\n')
        self.assertTrue(err.endswith('diagnostic\n'), err)
        self.assertEqual((path / 'stdout').read_text(), out)
        self.assertEqual((path / 'stderr').read_text(), 'diagnostic\n')
        self.assertEqual(json.loads((path / 'cleanup.json').read_text())['cache'], 'removed')
        self.assertFalse((path / 'modules').exists())
        self.assertEqual(json.loads((path / 'result.json').read_text())['exitCode'], 0)

    def test_failure_interruption_and_hold(self):
        for script, code, keep in [('exit 17', 17, False), ('kill -TERM $$', 143, False),
                                   (':', 0, True), ('touch ../KEEP', 0, False)]:
            with self.subTest(script=script):
                path, _, _ = trial(script, code, keep)
                self.assertTrue((path / 'modules/modules.timestamp').exists())
                self.assertEqual(json.loads((path / 'result.json').read_text())['exitCode'],
                                 -15 if code == 143 else code)

    def test_unknown_data_and_link_preserve_whole_cache(self):
        for change in ['touch notes.md', 'touch data.swiftmodule', 'ln modules.timestamp copy',
                       'ln -s /dev/null alias', 'mkdir data', 'mv ../modules ../old; mkdir ../modules']:
            with self.subTest(change=change):
                path, _, _ = trial(change)
                self.assertEqual(json.loads((path / 'cleanup.json').read_text())['cache'], 'retained')
                self.assertTrue(list(path.glob('*/modules.timestamp')))

    def test_pending_list_is_read_only_and_retest_gets_new_cache(self):
        failed, _, _ = trial('exit 3', 3)
        kept, _, _ = trial(keep=True)
        success, _, _ = trial()
        self.assertEqual(len({failed, kept, success}), 3)
        rows = {Path(item['path']): item['state'] for item in session.pending()}
        self.assertEqual(rows[failed], 'failed-or-interrupted')
        self.assertEqual(rows[kept], 'kept-for-follow-up')
        self.assertNotIn(success, rows)
        self.assertTrue((failed / 'modules/modules.timestamp').is_file())
        self.assertTrue((kept / 'modules/modules.timestamp').is_file())

    def test_live_descendant_keeps_cache(self):
        path, _, _ = trial('sleep 3 </dev/null >/dev/null 2>&1 &')
        self.assertIn('Child process', json.loads((path / 'cleanup.json').read_text())['reason'])
        self.assertTrue((path / 'modules/modules.timestamp').exists())

    def test_external_reader(self):
        # A separate process group has the module open. The test worker itself exits.
        proc = launch('bash', '-c', '''
cd "$HANQ_MODULE_CACHE"
touch modules.timestamp
while [[ ! -e ../ready ]]; do sleep .05; done
''', options=('--final',))
        line = proc.stderr.readline()
        path = Path(line.split('HanQ session ')[1].strip())
        for _ in range(200):
            if (path / 'modules/modules.timestamp').exists():
                break
            time.sleep(.01)
        with (path / 'modules/modules.timestamp').open():
            (path / 'ready').touch()
            proc.communicate(timeout=30)
        self.assertEqual(proc.returncode, 0)
        self.assertIn('open-file', json.loads((path / 'cleanup.json').read_text())['reason'])
        self.assertTrue((path / 'modules/modules.timestamp').is_file())


if __name__ == '__main__':
    unittest.main()
