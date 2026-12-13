from pathlib import Path
import subprocess
import sys
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'scripts'))
import build_space as space
import compiler_session


class SpaceTests(unittest.TestCase):
    def test_one_volume_sums_before_comparing(self):
        budgets = [(space.TEMP, 123), (space.TEMP / 'absent/new', 456)]
        for delta in (-1, 0, 1):
            free = space.FLOOR + 579 + delta
            with patch.object(space.shutil, 'disk_usage', return_value=SimpleNamespace(free=free)):
                if delta < 0:
                    with self.assertRaisesRegex(ValueError, '2,000,000,579'):
                        space.check(budgets)
                else:
                    self.assertEqual(space.check(budgets)[0]['required'], space.FLOOR + 579)

    def test_distinct_volumes(self):
        usage = lambda path: SimpleNamespace(free=space.FLOOR + (123 if path == '/a' else 456))
        with patch.object(Path, 'resolve', lambda p: p), patch.object(Path, 'exists', return_value=True), \
                patch.object(Path, 'stat', lambda p: SimpleNamespace(st_dev=str(p))), \
                patch.object(space.shutil, 'disk_usage', side_effect=usage):
            self.assertEqual(len(space.check([(Path('/a'), 123), (Path('/b'), 456)])), 2)
            with self.assertRaises(ValueError):
                space.check([(Path('/a'), 124), (Path('/b'), 455)])

    def test_candidate_refuses_before_writing_or_launching(self):
        with patch.object(space.shutil, 'disk_usage', return_value=SimpleNamespace(free=space.FLOOR)), \
                patch.object(compiler_session.tempfile, 'mkdtemp') as create, \
                patch.object(compiler_session, 'command_result') as run, \
                patch.dict(compiler_session.os.environ, {}, clear=True):
            with self.assertRaisesRegex(ValueError, '공간 부족'):
                compiler_session.run(['false'], mode='candidate')
            create.assert_not_called()
            run.assert_not_called()

    def test_extra_estimate_stops_real_cli(self):
        p = subprocess.run([sys.executable, '-B', str(space.ROOT / 'scripts/compiler_session.py'),
                            '--extra-mib', '1000000000', '--', 'echo', 'unexpected'], capture_output=True)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn('공간 부족', p.stderr.decode())
        self.assertEqual(p.stdout, b'')


if __name__ == '__main__':
    unittest.main()
