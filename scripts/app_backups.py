"""Publish a verified HanQ bundle. Only this checkout's new receipts can own a backup."""
import argparse
import contextlib
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys
import tempfile
import time
import uuid

from compiler_session import fingerprint, signature

ROOT = Path(__file__).resolve().parents[1]
OUTPUTS = {'normal': 'build/HanQ.app', 'candidate': 'build/candidate/HanQ.app'}
BASE = Path('.build/hanq/backups/managed-v1')
OWNER = 'HANQ_BACKUP_RUN'


def owned(path, private=False):
    s = path.lstat()
    if (not stat.S_ISDIR(s.st_mode) or s.st_uid != os.getuid() or path.resolve() != path
            or (private and stat.S_IMODE(s.st_mode) != 0o700)):
        raise ValueError('Untrusted directory: ' + str(path))
    return [s.st_dev, s.st_ino]


def directory(relative, create=False):
    path = ROOT
    for name in relative.parts:
        path = path / name
        if create and not os.path.lexists(path):
            path.mkdir(mode=0o700, exist_ok=True)
        owned(path, path == ROOT / BASE)
    return path


def bundle(path):
    """Check the whole tree, including permissions and Sparkle's internal links."""
    device, inode = owned(path)
    rows = []
    stats = {}
    allocated = 0

    def visit(p):
        nonlocal allocated
        s = p.lstat()
        if s.st_dev != device or s.st_uid != os.getuid():
            raise ValueError('Foreign volume or owner')
        key = p.relative_to(path)
        stats[key] = signature(s)
        allocated += s.st_blocks * 512
        if stat.S_ISDIR(s.st_mode):
            value = ''
            for item in sorted(p.iterdir()):
                visit(item)
        elif stat.S_ISLNK(s.st_mode):
            value = os.readlink(p)
            if os.path.isabs(value) or path not in p.resolve(strict=True).parents:
                raise ValueError('External bundle link')
        elif stat.S_ISREG(s.st_mode):
            value = fingerprint(p)
        else:
            raise ValueError('Special file in bundle')
        if signature(p.lstat()) != stats[key]:
            raise ValueError('Bundle changed during inspection')
        rows.append([str(key), s.st_mode, value])

    visit(path)
    digest = hashlib.sha256(json.dumps(rows).encode()).hexdigest()
    return dict(digest=digest, node=[device, inode], bytes=allocated), stats


def inspect(path):
    content, stats = bundle(path)
    plist = plistlib.loads((path / 'Contents/Info.plist').read_bytes())
    exe = path / 'Contents/MacOS/HanQ'
    if (plist['CFBundleIdentifier'] != 'taek.in.hanq' or plist['CFBundleExecutable'] != 'HanQ'
            or not re.fullmatch('[1-9][0-9]*', plist['CFBundleVersion']) or not os.access(exe, os.X_OK)):
        raise ValueError('Invalid HanQ app')
    subprocess.run(['/usr/bin/codesign', '--verify', '--deep', '--strict', path], check=True)
    details = subprocess.run(['/usr/bin/codesign', '-d', '--verbose=4', path],
                             check=True, capture_output=True, text=True).stderr
    fields = dict(line.split('=', 1) for line in details.splitlines() if '=' in line)
    if fields.get('Identifier') != 'taek.in.hanq' or not fields.get('CDHash'):
        raise ValueError('Invalid signing identity')
    manifest = path / 'Contents/Resources/HanQBuild.json'
    data = json.loads(manifest.read_bytes()) if manifest.is_file() else {}
    inputs = json.dumps(data.get('sourceSHA256', {}), sort_keys=True).encode()
    content.update(build=plist['CFBundleVersion'], commit=data.get('sourceCommit'),
                   inputs=hashlib.sha256(inputs).hexdigest(), executable=fingerprint(exe),
                   development=data.get('development'), cdhash=fields['CDHash'],
                   adhoc=fields.get('Signature') == 'adhoc')
    if bundle(path)[1] != stats:
        raise ValueError('Bundle changed during validation')
    return content


def clean_source():
    def git(*args):
        return subprocess.check_output(['git', *args], cwd=ROOT, text=True).strip()
    if git('status', '--porcelain', '--untracked-files=normal'):
        return None
    return git('rev-parse', 'HEAD')


def write(path, data):
    fd, name = tempfile.mkstemp(prefix='next-', dir=path.parent)
    with os.fdopen(fd, 'w') as stream:
        json.dump(data, stream, indent=2, sort_keys=True)
        stream.write('\n')
        stream.flush()
        os.fsync(stream.fileno())
    if json.loads(Path(name).read_text()) != data:
        raise OSError('Receipt write failed')
    os.replace(name, path)


def read(path):
    fingerprint(path)
    return json.loads(path.read_text())


def app_path(base, item):
    if not re.fullmatch('[a-f0-9]{32}', item['id']):
        raise ValueError('Invalid backup ID')
    return base / (item['id'] + '.app')


@contextlib.contextmanager
def registry(create=False, shared=False):
    base = directory(BASE, create)
    fd = os.open(base, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fcntl.flock(fd, (fcntl.LOCK_SH if shared else fcntl.LOCK_EX) | fcntl.LOCK_NB)
        index = base / 'index.json'
        key = dict(schema=1, checkout=str(ROOT), node=owned(base, True))
        if os.path.lexists(index):
            data = read(index)
            if any(data[k] != v for k, v in key.items()):
                raise ValueError('Changed backup registry')
        else:
            data = dict(**key, current={}, history=[])
        yield base, data
    finally:
        os.close(fd)


def output_for(lane):
    relative = Path(OUTPUTS[lane])
    return directory(relative.parent) / relative.name


def snapshot(output):
    return inspect(output) if os.path.lexists(output) else None


def prepare(stage, lane):
    # Never place a displaced app inside the shell's disposable build stage.
    with registry(create=True, shared=True):
        old = snapshot(output_for(lane))
        write(stage / 'before.json', dict(lane=lane, previous=old, commit=clean_source()))


def idle(app):
    opened = subprocess.run(['/usr/sbin/lsof', '-nP', '+D', app], capture_output=True, timeout=20)
    ps = subprocess.run(['/bin/ps', '-axww', '-o', 'command='], capture_output=True, timeout=10)
    if (opened.returncode != 1 or opened.stdout or opened.stderr or ps.returncode
            or not ps.stdout or ps.stderr or os.fsencode(app) in ps.stdout):
        raise ValueError('App in use or process check incomplete: ' + str(app))


def entry(lane, info, reason):
    return dict(id=uuid.uuid4().hex, lane=lane, app=info, created=time.time_ns(),
                status='hold', reason=reason)


def publish(stage, lane):
    before = read(stage / 'before.json')
    app = stage / 'HanQ.app'
    new = inspect(app)
    with registry(create=True) as (base, data):
        output = output_for(lane)
        old = snapshot(output)
        if before['lane'] != lane or before['previous'] != old:
            raise ValueError('Output changed during the build')
        prior = data['current'].get(lane)
        if old and (not prior or prior['app'] != old):
            prior = entry(lane, old, 'unmanaged-or-changed')
        if old and new['digest'] == old['digest']:
            print('Identical app, keeping existing output and backup history')
            return
        current = entry(lane, new, 'not-final')
        owner = os.environ.get(OWNER)
        if not new['adhoc']:
            current['reason'] = 'certificate'
        elif not new['commit'] or before['commit'] != new['commit'] or clean_source() != new['commit']:
            current['reason'] = 'uncommitted-or-changed'
        elif owner:
            current.update(status='pending', reason='awaiting-verification', owner=owner)
        if old:
            dest = app_path(base, prior)
            if os.path.lexists(dest):
                raise ValueError('Backup path already exists')
            idle(output)
            if snapshot(output) != old:
                raise ValueError('Previous app changed before swap')
            data['history'].append(prior)
            os.rename(output, dest)
        data['current'][lane] = current
        try:
            os.rename(app, output)
            if inspect(output) != new:
                raise ValueError('Installed output differs from staged app')
            write(base / 'index.json', data)
        except BaseException:
            if not os.path.lexists(app) and os.path.lexists(output) and owned(output) == new['node']:
                os.rename(output, app)
            if old and not os.path.lexists(output):
                os.rename(dest, output)
            raise
        if old:
            print('Previous app:', dest)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=['prepare', 'publish', 'list'])
    parser.add_argument('--stage', type=Path)
    parser.add_argument('--lane', choices=list(OUTPUTS))
    args = parser.parse_args()
    if args.action == 'list':
        if not os.path.lexists(ROOT / BASE):
            print('No managed backups')
            return
        with registry(shared=True) as (_, data):
            print(json.dumps(data, indent=2))
        return
    path = args.stage
    if (not args.lane or not path or path.parent != ROOT / '.build/hanq'
            or not re.fullmatch(r'stage\.[A-Za-z0-9]+', path.name)):
        parser.error('Expected private build stage and output lane')
    owned(path, True)
    (prepare if args.action == 'prepare' else publish)(path, args.lane)


if __name__ == '__main__':
    try:
        main()
    except (KeyError, OSError, ValueError, subprocess.SubprocessError) as error:
        sys.exit('App output retained or requires review: ' + str(error))
