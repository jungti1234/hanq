#!/usr/bin/env python3
"""Run one test command and its compilers in a private, non-relocatable workspace."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time

import build_space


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


def capture(source, target, path):
    digest = hashlib.sha256()
    with path.open('xb') as log, source:
        while True:
            block = source.read1(65536)
            if not block:
                break
            log.write(block)
            digest.update(block)
            target.write(block)
            target.flush()
        log.flush()
        os.fsync(log.fileno())
    if fingerprint(path) != digest.hexdigest():
        raise OSError('Could not verify ' + path.name)
    return digest.hexdigest()


def fingerprint(path):
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1:
        raise ValueError('Changed receipt or log')
    result = hashlib.sha256()
    with path.open('rb') as file:
        for block in iter(lambda: file.read(65536), b''):
            result.update(block)
    return result.hexdigest()


def command_result(command, env, root, final):
    if not final:
        return subprocess.run(command, env=env).returncode, {}, None
    # Keep stdout and stderr separate for commands returning machine-readable output.
    with subprocess.Popen(command, env=env, start_new_session=True, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE) as proc:
        try:
            with ThreadPoolExecutor(max_workers=2) as pool:
                streams = {name: pool.submit(capture, getattr(proc, name), getattr(sys, name).buffer,
                                             root / name) for name in ('stdout', 'stderr')}

                def interrupt(signum, frame):
                    try:
                        os.killpg(proc.pid, signum)
                    except ProcessLookupError:
                        pass
                    raise KeyboardInterrupt

                with ExitStack() as handlers:
                    for sig in (signal.SIGINT, signal.SIGHUP, signal.SIGTERM):
                        handlers.callback(signal.signal, sig, signal.signal(sig, interrupt))
                    code = proc.wait()
                return code, {name: job.result() for name, job in streams.items()}, proc.pid
        except BaseException:
            try:
                os.killpg(proc.pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
            raise


def signature(info):
    return (info.st_dev, info.st_ino, info.st_uid, info.st_nlink, info.st_mode,
            info.st_size, info.st_mtime_ns, info.st_ctime_ns, info.st_blocks)


def inventory(cache):
    entries = {}

    def visit(folder, depth):
        for path in folder.iterdir():
            s = path.lstat()
            key = path.relative_to(cache)
            if s.st_uid != os.getuid() or s.st_dev != cache.stat().st_dev:
                raise ValueError('Foreign owner or volume')
            if stat.S_ISDIR(s.st_mode):
                if depth or not re.fullmatch('[A-Z0-9]+', path.name):
                    raise ValueError('Unexpected cache directory')
                visit(path, depth + 1)
            elif stat.S_ISREG(s.st_mode) and s.st_nlink == 1:
                with path.open('rb') as file:
                    header = file.read(4)
                if not ((depth == 1 and path.suffix == '.pcm' and header == b'\xcf\xfa\xed\xfe')
                        or (depth == 0 and path.suffix == '.swiftmodule' and header == b'\xe2\x9c\xa8\x0e')
                        or (depth == 0 and path.name == 'modules.timestamp' and not header)):
                    raise ValueError('Unknown cache file')
            else:
                raise ValueError('Unexpected link or special file')
            entries[key] = signature(s)
    visit(cache, 0)
    return entries


def idle(cache, group):
    try:
        os.killpg(group, 0)
    except ProcessLookupError:
        pass
    else:
        raise ValueError('Child process still running')
    opened = subprocess.run(['/usr/sbin/lsof', '-nP', '+D', cache], capture_output=True, timeout=20)
    if opened.returncode != 1 or opened.stdout or opened.stderr:
        raise ValueError('Cache in use or open-file check incomplete')
    running = subprocess.run(['/bin/ps', '-axww', '-o', 'command='], capture_output=True, timeout=10)
    if running.returncode or not running.stdout or running.stderr or os.fsencode(cache) in running.stdout:
        raise ValueError('Cache referenced or process check incomplete')


def clean_owned(root, info, logs, group):
    # No CLI accepts a path to remove. Only a successful live owner can enter here.
    cache = root / 'modules'

    def check():
        fingerprint(root / 'start.json')
        if (identity(root) != info['root'] or identity(cache) != info['cache']
                or info['pid'] != os.getpid() or os.path.lexists(root / 'KEEP')
                or json.loads((root / 'start.json').read_text()) != info
                or any(fingerprint(root / k) != v for k, v in logs.items())):
            raise ValueError('Session, evidence or keep request changed')
    check()
    files = inventory(cache)
    idle(cache, group)
    check()
    if inventory(cache) != files:
        raise ValueError('Cache changed during inspection')
    # Resolve each component relative to an open directory, without following links.
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    with ExitStack() as stack:
        def directory(path, parent=None):
            fd = os.open(path, flags, dir_fd=parent)
            stack.callback(os.close, fd)
            return fd
        home = directory(root)
        top = directory('modules', home)
        fds = {Path('.'): top}
        for fd, key in [(home, 'root'), (top, 'cache')]:
            s = os.fstat(fd)
            if [s.st_dev, s.st_ino] != info[key]:
                raise ValueError('Cache replaced')
        for path, expected in files.items():
            if stat.S_ISDIR(expected[4]):
                fd = directory(path.name, top)
                if signature(os.fstat(fd)) != expected:
                    raise ValueError('Changed cache directory')
                fds[path] = fd
        for path, expected in files.items():
            if stat.S_ISREG(expected[4]):
                fd = fds[path.parent]
                if signature(os.stat(path.name, dir_fd=fd, follow_symlinks=False)) != expected:
                    raise ValueError('Changed cache file')
                os.unlink(path.name, dir_fd=fd)
        for path in fds:
            if path != Path('.'):
                os.rmdir(path.name, dir_fd=top)
        os.rmdir('modules', dir_fd=home)
    return dict(entries=len(files), allocatedBytes=sum(item[-1] * 512 for item in files.values()))


def status(root):
    if root.parent != TMP or not root.name.startswith('hanq-session-'):
        raise ValueError('Expected a test session under /private/tmp')
    identity(root)
    for name in ('start.json', 'result.json', 'cleanup.json', 'backups.json'):
        path = root / name
        if path.exists():
            fingerprint(path)
            print(name, path.read_text().strip())
    print('modules present:', (root / 'modules').exists())


def pending():
    """Read only our private receipts. Even verified success is not deletion authority."""
    for root in sorted(TMP.glob('hanq-session-*')):
        try:
            rid = identity(root)
            cache = root / 'modules'
            if not os.path.lexists(cache):
                continue
            start = root / 'start.json'
            fingerprint(start)
            info = json.loads(start.read_text())
            if rid != info['root'] or identity(cache) != info['cache']:
                raise ValueError('Changed identity')
            result = root / 'result.json'
            if not os.path.lexists(result):
                state = 'running-or-interrupted'
            else:
                fingerprint(result)
                verdict = json.loads(result.read_text())
                if verdict.get('exitCode') != 0:
                    state = 'failed-or-interrupted'
                elif not verdict.get('final') or os.path.lexists(root / 'KEEP'):
                    state = 'kept-for-follow-up'
                else:
                    state = 'review-required'
            if any(cache.iterdir()) or state == 'running-or-interrupted':
                yield dict(path=str(root), state=state, pid=info['pid'], source=info.get('source'))
        except (KeyError, ValueError, TypeError, OSError):
            # Never descend into a changed or foreign directory.
            continue


def source_identity():
    try:
        commit = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True,
                                         stderr=subprocess.DEVNULL).strip()
        return commit if re.fullmatch('[0-9a-f]{40,64}', commit) else None
    except (OSError, subprocess.CalledProcessError):
        return None


def run(command, final=False, mode="test", extra=0):
    if SESSION in os.environ:
        raise ValueError('Nested commands already inherit the test session')
    space = build_space.preflight(mode, extra)
    root = Path(tempfile.mkdtemp(prefix='hanq-session-', dir=TMP))
    cache = root / 'modules'
    cache.mkdir(mode=0o700)
    info = dict(pid=os.getpid(), root=identity(root), cache=identity(cache),
                compiler=compiler(), space=space, workingDirectory=str(Path.cwd()), started=time.time())
    info.update(source=source_identity(), final=final, mode=mode)
    record(root, 'start.json', info)
    print('HanQ session ' + str(root), file=sys.stderr, flush=True)
    env = os.environ.copy()
    env.pop(BUILD_ROOT, None)
    env.pop('HANQ_BACKUP_RUN', None)
    if final:
        env['HANQ_BACKUP_RUN'] = str(root)
    if mode == 'development':
        # Normal builds retain the existing checkout cache, including in child tests.
        env[BUILD_ROOT] = str(ROOT)
    else:
        env[SESSION] = str(root)
        env[MODULES] = str(cache)
    try:
        code, logs, group = command_result(command, env, root, final)
    except BaseException:
        record(root, 'result.json', dict(cache='retained', ended=time.time(), interrupted=True))
        raise
    record(root, 'result.json', dict(exitCode=code, ended=time.time(), logs=logs,
                                    final=final, eligible=bool(final and code == 0)))
    if final and code == 0:
        proof = dict(logs, **{'result.json': fingerprint(root / 'result.json')})
        before = shutil.disk_usage(root).free
        try:
            stats = clean_owned(root, info, proof, group)
            decision = dict(cache='removed', **stats)
        except (ValueError, OSError, subprocess.TimeoutExpired) as error:
            decision = dict(cache='retained', reason=str(error))
            print('HanQ cache retained:', error, file=sys.stderr)
        decision.update(freeBefore=before, freeAfter=shutil.disk_usage(root).free)
        record(root, 'cleanup.json', decision)
        if decision['cache'] == 'removed' and any(root.glob('publication-*.json')):
            import app_backups

            def verify():
                if (identity(root) != info['root'] or os.path.lexists(root / 'KEEP')
                        or json.loads((root / 'start.json').read_text()) != info
                        or any(fingerprint(root / k) != v for k, v in proof.items())):
                    raise ValueError('Test session changed')

            try:
                report = app_backups.finish(root, verify)
                record(root, 'backups.json', dict(decisions=report))
            except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
                print('HanQ backup review required:', error, file=sys.stderr)
                record(root, 'backups.json', dict(review=str(error)))
    return code if code >= 0 else 128 - code


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_mutually_exclusive_group()
    actions.add_argument('--check', action='store_true')
    actions.add_argument('--pending', action='store_true', help='list outstanding test caches without changes')
    actions.add_argument('--status', type=Path)
    actions.add_argument('--final', action='store_true', help='save logs and clean after verified success')
    actions.add_argument('--keep', action='store_true', help='retain cache for follow-up (default)')
    parser.add_argument('--mode', choices=['development', 'candidate', 'test', 'child'], default='test')
    parser.add_argument('--extra-mib', type=int, default=0)
    parser.add_argument('command', nargs=argparse.REMAINDER)
    args = parser.parse_args()
    if args.extra_mib < 0:
        parser.error('Expected a non-negative space estimate')
    extra = args.extra_mib * build_space.MIB
    if args.pending:
        for entry in pending():
            print(json.dumps(entry, sort_keys=True))
        return 0
    if args.status:
        status(args.status)
        return 0
    if args.check:
        build_space.preflight(args.mode, extra)
        print(current())
        return 0
    if len(args.command) < 2 or args.command[0] != '--':
        parser.error('Use -- followed by the test command')
    if args.mode not in ('candidate', 'test', 'development'):
        parser.error('Cannot start a child as a new session')
    return run(args.command[1:], args.final, args.mode, extra)


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (KeyError, ValueError, OSError) as error:
        sys.exit(str(error))
