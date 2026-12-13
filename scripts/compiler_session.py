#!/usr/bin/env python3
"""Run one test command and its compilers in a private, non-relocatable workspace."""
import argparse
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
TMP = Path('/private/tmp')
SESSION = 'HANQ_TEST_SESSION'
MODULES = 'HANQ_MODULE_CACHE'
BUILD_ROOT = 'HANQ_DEVELOPMENT_ROOT'


def compiler():
    return dict(swiftc=shutil.which('swiftc'), **{
        k: os.environ.get(k) for k in ('SDKROOT', 'DEVELOPER_DIR', 'TOOLCHAINS', 'SWIFT_EXEC',
                                       'SWIFT_DRIVER_SWIFT_FRONTEND_EXEC')})


def identity(path):
    info = path.lstat()
    if (path.resolve(strict=True) != path or not stat.S_ISDIR(info.st_mode)
            or info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o700):
        raise ValueError('Unsafe test directory: ' + str(path))
    return [info.st_dev, info.st_ino]


def record(root, name, data):
    payload = (json.dumps(data, sort_keys=True, indent=2) + '\n').encode()
    with (root / name).open('xb') as file:
        file.write(payload)
        file.flush()
        os.fsync(file.fileno())
    if (root / name).read_bytes() != payload:
        raise OSError('Could not verify test receipt')


def current():
    if SESSION not in os.environ:
        return ROOT / '.build/hanq/module-cache'
    root = Path(os.environ[SESSION])
    if root.parent != TMP or not root.name.startswith('hanq-session-'):
        raise ValueError('Invalid test session path')
    rid = identity(root)
    cache = root / 'modules'
    receipt = root / 'start.json'
    if not stat.S_ISREG(receipt.lstat().st_mode):
        raise ValueError('Invalid session receipt')
    info = json.loads(receipt.read_text())
    if (info['root'] != rid or info['cache'] != identity(cache)
            or info['compiler'] != compiler() or os.environ.get(MODULES) != str(cache)
            or (root / 'result.json').exists()):
        raise ValueError('Changed test session or toolchain. Start a new test session.')
    os.kill(info['pid'], 0)
    return cache


def run(command):
    if SESSION in os.environ:
        raise ValueError('Nested commands already inherit the test session')
    root = Path(tempfile.mkdtemp(prefix='hanq-session-', dir=TMP))
    cache = root / 'modules'
    cache.mkdir(mode=0o700)
    info = dict(pid=os.getpid(), root=identity(root), cache=identity(cache),
                compiler=compiler(), workingDirectory=str(Path.cwd()), started=time.time())
    record(root, 'start.json', info)
    print('HanQ session ' + str(root), file=sys.stderr, flush=True)
    env = os.environ.copy()
    env.pop(BUILD_ROOT, None)
    env[SESSION] = str(root)
    env[MODULES] = str(cache)
    result = subprocess.run(command, env=env)
    code = result.returncode
    record(root, 'result.json', dict(exitCode=code, ended=time.time(), cache='retained'))
    return code if code >= 0 else 128 - code


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', action='store_true')
    parser.add_argument('command', nargs=argparse.REMAINDER)
    args = parser.parse_args()
    if args.check:
        print(current())
        return 0
    if len(args.command) < 2 or args.command[0] != '--':
        parser.error('Use -- followed by the test command')
    return run(args.command[1:])


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (KeyError, ValueError, OSError) as error:
        sys.exit(str(error))
