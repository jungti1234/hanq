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

from compiler_session import fingerprint, record, signature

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
        identical = old and new['digest'] == old['digest']
        if identical and prior['status'] != 'verified':
            # An older hold or an incomplete run cannot be cleared by rebuilding.
            print('Identical protected app, keeping existing output and backup history')
            return
        current = prior if identical else entry(lane, new, 'not-final')
        current.pop('proof', None)
        owner = os.environ.get(OWNER)
        if not new['adhoc']:
            current.update(status='hold', reason='certificate')
        elif not new['commit'] or before['commit'] != new['commit'] or clean_source() != new['commit']:
            current.update(status='hold', reason='uncommitted-or-changed')
        elif owner:
            run = Path(owner)
            if run.parent != Path('/private/tmp') or not run.name.startswith('hanq-session-'):
                raise ValueError('Invalid build owner')
            owned(run, True)
            current.update(status='pending', reason='awaiting-verification', owner=owner)
            record(run, 'publication-' + current['id'] + '.json', dict(lane=lane, id=current['id']))
        else:
            current.update(status='hold', reason='kept-for-follow-up')

        if identical:
            # Same file, new test. Do not rely on a prior success if this run fails.
            write(base / 'index.json', data)
            print('Identical app, retaining the existing bundle and recording the retest')
            return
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


def reproducible(path, app):
    """Require exact committed inputs and a reachable, non-release source revision."""
    commit = app['commit']
    if not re.fullmatch('[a-f0-9]{40,64}', commit or ''):
        return False
    if subprocess.run(['git', 'merge-base', '--is-ancestor', commit, 'HEAD'], cwd=ROOT).returncode:
        return False
    if subprocess.check_output(['git', 'tag', '--points-at', commit], cwd=ROOT).strip():
        return False
    manifest = read(path / 'Contents/Resources/HanQBuild.json')
    sources = manifest['sourceSHA256']
    if not {'scripts/app_backups.py', 'version.env', 'Sources/HanQ/main.swift'} <= sources.keys():
        return False
    # Pass blob names over stdin, never as revision options or shell code.
    names = sorted(sources)
    if any(not re.fullmatch(r'[\w./ -]+', name) or '..' in name for name in names):
        return False
    refs = ''.join(commit + ':' + name + '\n' for name in names)
    blobs = subprocess.check_output(['git', 'cat-file', '--batch'], input=refs.encode(), cwd=ROOT)
    offset = 0
    for name in names:
        stop = blobs.index(b'\n', offset)
        fields = blobs[offset:stop].split()
        if len(fields) != 3 or fields[1] != b'blob':
            return False
        offset = stop + 1 + int(fields[2])
        if hashlib.sha256(blobs[stop + 1:offset]).hexdigest() != sources[name]:
            return False
        offset += 1
    return offset == len(blobs)


def pin(lane, token):
    with registry() as (base, data):
        rows = [*data['history'], *data['current'].values()]
        item, = [r for r in rows if r['lane'] == lane and r['id'] == token]
        if item['status'] == 'retired':
            raise ValueError('Backup already retired')
        item.update(status='hold', reason='pinned')
        write(base / 'index.json', data)


def decisions(base, data, lane):
    """Report only. The latest two distinct verified predecessors stay in each mode."""
    output = output_for(lane)
    current = data['current'][lane]
    ok = (current['status'] == 'verified' and not os.path.lexists(base / 'KEEP')
          and snapshot(output) == current['app'])
    retained = set()
    seen = set()
    for item in reversed(data['history']):
        if item['lane'] != lane or item['status'] == 'retired':
            continue
        path = app_path(base, item)
        if path in seen or item['id'] == current['id']:
            raise ValueError('Conflicting backup receipts')
        seen.add(path)
        app = item['app']
        if item['status'] != 'verified':
            reason = item['reason']
        elif not ok or app['development'] != current['app']['development']:
            reason = 'no-verified-successor-in-mode'
        elif not app['adhoc'] or not item.get('proof') or type(app['development']) is not bool:
            reason = 'protected'
        elif (not os.path.lexists(path) or inspect(path) != app
              or not reproducible(path, app)):
            # Never expire a fallback on the strength of missing or damaged copies.
            ok = False
            reason = 'changed-or-source-unavailable'
        elif len(retained) < 2 and app['digest'] not in retained:
            retained.add(app['digest'])
            reason = 'rollback'
        else:
            reason = 'eligible'
        yield item, path, reason


def unlink_bundle(path, files):
    """Delete only the inspected entries relative to the original, open directories."""
    if bundle(path)[1] != files:
        raise ValueError('Replaced file or directory')
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    with contextlib.ExitStack() as stack:
        def opened(name, parent=None):
            fd = os.open(name, flags, dir_fd=parent)
            stack.callback(os.close, fd)
            return fd

        parent = opened(path.parent)
        fds = {}
        for key, sig in files.items():
            if stat.S_ISDIR(sig[4]):
                fd = opened(path.name, parent) if key == Path('.') else opened(key.name, fds[key.parent])
                if signature(os.fstat(fd)) != sig:
                    raise ValueError('Replaced directory')
                fds[key] = fd
        for key, sig in reversed(list(files.items())):
            fd = parent if key == Path('.') else fds[key.parent]
            name = path.name if key == Path('.') else key.name
            now = signature(os.stat(name, dir_fd=fd, follow_symlinks=False))
            if stat.S_ISDIR(sig[4]):
                if now[:3] != sig[:3]:
                    raise ValueError('Replaced directory')
                os.rmdir(name, dir_fd=fd)
            else:
                if now != sig:
                    raise ValueError('Replaced file')
                os.unlink(name, dir_fd=fd)


def finish(root, verify):
    """Invoked only by the successful parent after log verification. No deletion CLI."""
    notes = sorted(root.glob('publication-*.json'))
    if not notes:
        return []
    with registry() as (base, data):
        verify()
        touched = set()
        report = []
        for note in notes:
            msg = read(note)
            lane = msg['lane']
            item = data['current'].get(lane)
            if not item or item.get('owner') != str(root) or item['status'] != 'pending':
                continue
            if (item['id'] != msg['id'] or item['app'] != snapshot(output_for(lane))
                    or item['app']['commit'] != clean_source()):
                continue
            item.update(status='verified', reason='automated-tests',
                        proof=fingerprint(root / 'result.json'))
            touched.add(lane)
        if not touched:
            return []
        index = base / 'index.json'
        verify()
        write(index, data)
        for lane in sorted(touched):
            plan = list(decisions(base, data, lane))
            for item, path, reason in plan:
                info = dict(id=item['id'], build=item['app']['build'], lane=lane, reason=reason)
                report.append(info)
                if reason != 'eligible' or item['status'] != 'verified':
                    continue
                # Recheck before unlink. A missing or damaged rollback blocks the batch.
                if any(r == 'changed-or-source-unavailable' for _, _, r in plan):
                    info['reason'] = 'review-required'
                    continue
                desc, files = bundle(path)
                idle(path)
                verify()
                if (owned(base, True) != data['node'] or read(index) != data
                        or os.path.lexists(base / 'KEEP') or inspect(path) != item['app']
                        or not reproducible(path, item['app'])
                        or snapshot(output_for(lane)) != data['current'][lane]['app']
                        or any(inspect(p) != other['app'] for other, p, tag in plan if tag == 'rollback')
                        or bundle(path)[1] != files):
                    raise ValueError('Backup or evidence changed')
                verify()
                # A failed cleanup must leave a visible hold, never a future retry target.
                item.update(status='hold', reason='retirement-started')
                write(index, data)
                unlink_bundle(path, files)
                item.update(status='retired', reason='verified-history', retired=time.time_ns())
                info.update(reason='retired', allocated=desc['bytes'])
                write(index, data)
        return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=['prepare', 'publish', 'list', 'pin'])
    parser.add_argument('--stage', type=Path)
    parser.add_argument('--lane', choices=list(OUTPUTS))
    parser.add_argument('--id', help='pin a current or historical bundle by ID')
    args = parser.parse_args()
    if args.action == 'pin':
        if not args.lane or not args.id:
            parser.error('Expected --lane and --id')
        pin(args.lane, args.id)
        return
    if args.action == 'list':
        if not os.path.lexists(ROOT / BASE):
            print('No managed backups')
            return
        with registry(shared=True) as (base, data):
            for lane, item in data['current'].items():
                if args.lane and args.lane != lane:
                    continue
                print(lane, item['id'], item['app']['build'], 'current', item['status'], item['reason'])
                for other, path, reason in decisions(base, data, lane):
                    print(lane, other['id'], other['app']['build'], reason, path)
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
