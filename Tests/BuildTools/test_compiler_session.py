import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / 'scripts'
sys.path.insert(0, str(SCRIPTS))
import compiler_session as session


def launch(*args, options=()):
    env = os.environ.copy()
    for key in (session.SESSION, session.MODULES, session.BUILD_ROOT):
        env.pop(key, None)
    runner = [str(SCRIPTS / 'compiler_session.py')]
    if session.TMP != Path('/private/tmp'):
        # Keep intentional failures out of real follow-up lists.
        runner = ['-c', """import sys
from pathlib import Path
sys.path.insert(0, 'scripts')
import compiler_session as module
module.TMP = Path(sys.argv.pop(1))
sys.exit(module.main())
""", str(session.TMP)]
    return subprocess.Popen([sys.executable, '-B', *runner, *options, '--', *args],
                            env=env, cwd=ROOT, text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE)


def finish(proc, code=0):
    out, err = proc.communicate(timeout=30)
    assert proc.returncode == code, (out, err, proc.returncode)
    path = Path(err.splitlines()[0].split('HanQ session ')[1])
    assert path.parent == session.TMP
    return path, out, err


class SessionTests(unittest.TestCase):
    def test_parallel_nested(self):
        script = '''
        set -eu
        source scripts/test-workspace.sh
        hanq_compiler_session test
        echo "$HANQ_MODULE_CACHE"
        bash -c 'source scripts/test-workspace.sh; hanq_compiler_session test; echo "$HANQ_MODULE_CACHE"'
        python3 -B scripts/compiler_session.py --check
        '''
        processes = [launch('bash', '-c', script) for _ in range(2)]
        roots = []
        for proc in processes:
            root, out, _ = finish(proc)
            self.assertEqual(out.splitlines(), [str(root / 'modules')] * 3)
            self.assertEqual(root.stat().st_mode & 0o777, 0o700)
            roots.append(root)
        self.assertNotEqual(*roots)

    def test_barrier_and_two_child_scripts_share_cache(self):
        with tempfile.TemporaryDirectory(dir=session.TMP) as tmp:
            compiler = Path(tmp) / 'swiftc'
            compiler.write_text("""#!/bin/bash
set -eu
while [[ $# -gt 0 ]]; do
    case "$1" in
        -module-cache-path) echo "$2" >> "$HANQ_TEST_SESSION/paths" ;;
        -o) echo "#!/bin/bash" > "$2"; chmod 700 "$2" ;;
    esac
    shift
done
""")
            compiler.chmod(0o700)
            env = os.environ.copy()
            for key in (session.SESSION, session.MODULES, session.BUILD_ROOT):
                env.pop(key, None)
            env['PATH'] = tmp + os.pathsep + env['PATH']
            proc = subprocess.Popen(['bash', 'scripts/test-source-switch-barrier.sh'], cwd=ROOT,
                                    text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
            root, _, err = finish(proc)
            self.assertEqual(err.count('HanQ session '), 1)
            self.assertEqual((root / 'paths').read_text().splitlines(), [str(root / 'modules')] * 3)

    def test_changed_toolchain_or_path_stops(self):
        for key in ['SDKROOT', 'HANQ_MODULE_CACHE', 'HANQ_TEST_SESSION']:
            root, _, _ = finish(launch('env', key + '=/invalid', sys.executable, '-B',
                                       'scripts/compiler_session.py', '--check'), 1)
            self.assertEqual(json.loads((root / 'result.json').read_text())['exitCode'], 1)

    def test_untouched_development_default(self):
        env = {k: v for k, v in os.environ.items() if k not in (session.SESSION, session.BUILD_ROOT)}
        got = subprocess.check_output([sys.executable, '-B', str(SCRIPTS / 'compiler_session.py'),
                                       '--check'], cwd=ROOT, text=True, env=env)
        self.assertEqual(got.strip(), str(ROOT / '.build/hanq/module-cache'))

    def test_no_inline_cache_in_launchers(self):
        files = [*SCRIPTS.glob('*.sh'), *SCRIPTS.glob('*.py'), *ROOT.glob('Tests/**/*.py')]
        for path in files:
            if path in (Path(__file__).resolve(), SCRIPTS / 'compiler_session.py',
                        SCRIPTS / 'test-workspace.sh'):
                continue
            data = path.read_text()
            self.assertNotIn('.build/hanq/module-cache', data, path)
            for line in data.splitlines():
                if '-module-cache-path' in line:
                    expected = 'compiler_session.current()' if path.suffix == '.py' else '"$HANQ_MODULE_CACHE"'
                    self.assertIn(expected, line, path)
                    if path.suffix == '.sh':
                        self.assertIn('hanq_compiler_session ', data, path)


if __name__ == '__main__':
    unittest.main()
