"""Content-addressed local copies for signed HanQ trials. No installation or TCC changes."""
import base64
import contextlib
import fcntl
import hashlib
import os
from pathlib import Path
import re
import runpy
import shutil
import stat
import subprocess
import tempfile
import zipfile

import app_backups as backup
from compiler_session import fingerprint, record

TMP = Path('/private/tmp')
SIGNATURE_FILES = ('Contents/MacOS/HanQ', 'Contents/_CodeSignature/CodeResources')
BLOCK = 4096


def require(condition, message):
    if not condition:
        raise ValueError(message)


def check_id(value):
    require(re.fullmatch('[0-9a-f]{64}', value), 'Expected full bundle digest')
    return value


def signature(app):
    return runpy.run_path(str(Path(__file__).with_name('sign-app.py')))['inspect'](app)


def stripped(app):
    with tempfile.TemporaryDirectory(prefix='hanq-code-', dir=TMP) as work:
        executable = Path(work) / 'HanQ'
        shutil.copyfile(app / SIGNATURE_FILES[0], executable)
        subprocess.run(['/usr/bin/codesign', '--remove-signature', executable], check=True)
        return fingerprint(executable)


def shape(app):
    """Everything outside the signature, including directory and symlink modes."""
    result = {}
    for node in [app, *app.rglob('*')]:
        name = str(node.relative_to(app))
        mode = node.lstat().st_mode
        if stat.S_ISLNK(mode):
            value = os.readlink(node)
        elif stat.S_ISREG(mode) and name not in SIGNATURE_FILES:
            value = fingerprint(node)
        else:
            value = None
        result[name] = (mode, value)
    return result


def delta(original, signed):
    # Re-signing ad hoc can yield the same CDHash with different executable bytes.
    files = {}
    for name in SIGNATURE_FILES:
        src = original / name
        dst = signed / name
        require(all(stat.S_ISREG(f.lstat().st_mode) and f.resolve() == f for f in (src, dst)),
                'Expected a local executable and resource signature')
        changes = {}
        with src.open('rb') as a, dst.open('rb') as b:
            while True:
                offset = a.tell()
                block = a.read(BLOCK)
                if not block:
                    break
                if block != b.read(BLOCK):
                    changes[str(offset)] = base64.b64encode(block).decode('ascii')
        files[name] = dict(size=src.stat().st_size, blocks=changes)
    return files


def apply_delta(app, changes):
    require(set(changes) == set(SIGNATURE_FILES), 'Unexpected patch target')
    for name, entry in changes.items():
        path = app / name
        require(path.resolve() == path and path.lstat().st_nlink == 1
                and stat.S_ISREG(path.lstat().st_mode), 'Unsafe patch target')
        size = entry['size']
        require(0 < size <= path.stat().st_size + 16 * 1024 * 1024, 'Invalid original size')
        with path.open('r+b') as f:
            for offset, value in entry['blocks'].items():
                pos = int(offset)
                buf = base64.b64decode(value, validate=True)
                require(0 <= pos < size and pos % BLOCK == 0 and len(buf) == min(BLOCK, size - pos),
                        'Invalid patch block')
                f.seek(pos)
                f.write(buf)
            f.truncate(size)


def extract(archive, expected, folder, modes):
    """Only extract a verified local ditto archive into a new private directory."""
    backup.owned(folder, True)
    require(not any(folder.iterdir()) and archive.resolve() == archive
            and fingerprint(archive) == check_id(expected), 'Changed archive or destination')
    with zipfile.ZipFile(archive) as z:
        for entry in z.infolist():
            name = Path(entry.filename)
            require(name.parts and name.parts[0] in ('HanQ.app', '__MACOSX')
                    and '..' not in name.parts, 'Unexpected ZIP member')
    subprocess.run(['/usr/bin/ditto', '-x', '-k', archive, folder], check=True)
    app = folder / 'HanQ.app'
    backup.owned(app)
    # ditto may apply the current umask to the modes of symbolic links.
    links = {str(p.relative_to(app)): p for p in app.rglob('*') if p.is_symlink()}
    require(links.keys() == modes.keys(), 'Link set changed')
    for name, link in links.items():
        require(link.parent.resolve() == link.parent and app in link.resolve(strict=True).parents
                and not os.path.isabs(os.readlink(link)), 'External link')
        mode = modes[name]
        require(0 <= mode <= 0o777, 'Invalid link permissions')
        if stat.S_IMODE(link.lstat().st_mode) != mode:
            os.lchmod(link, mode)
    return app


class Store:
    """One signed ZIP per bundle, with separately checked ad-hoc variants."""

    def __init__(self, path):
        self.root = Path(path)
        self.node = backup.owned(self.root, True)

    @contextlib.contextmanager
    def lock(self):
        fd = os.open(self.root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            require(self.node == backup.owned(self.root, True), 'Replaced archive root')
            yield
        finally:
            os.close(fd)

    def read(self, digest):
        item = self.root / (check_id(digest) + '.json')
        meta = backup.read(item)
        require(meta['signed'] == digest and meta['schema'] == 1, 'Wrong archive index')
        return meta

    def check(self, pair):
        meta = self.read(pair['signed'])
        require(fingerprint(self.root / (pair['signed'] + '.json')) == pair['index']
                and fingerprint(Path(meta['archive'])) == meta['sha256']
                and fingerprint(self.patch(pair)) == pair['patch'], 'Changed app archive')
        return meta

    def patch(self, pair):
        return self.root / (check_id(pair['signed']) + '-' + check_id(pair['original']) + '.json')

    def save(self, original, signed, existing=None, expected=None):
        """Optionally reuse a verified, permanent product ZIP instead of making a copy."""
        with self.lock():
            old, new = backup.inspect(original), backup.inspect(signed)
            sig = signature(signed)
            require(signed.name == 'HanQ.app' and old['adhoc'] and not new['adhoc']
                    and sig['mode'] == 'self-signed' and sig['certificateSHA1']
                    and 'cdhash' not in sig['designatedRequirement']
                    and shape(original) == shape(signed), 'Not a matching local signing pair')
            code = stripped(original)
            require(code == stripped(signed), 'The executable changed when signing')
            digest = new['digest']
            index = self.root / (digest + '.json')
            pair = dict(original=old['digest'], signed=digest)
            if not os.path.lexists(index):
                archive = existing or self.root / (digest + '.zip')
                if existing is None:
                    require(not os.path.lexists(archive), 'Unfinished archive')
                    subprocess.run(['/usr/bin/ditto', '-c', '-k', '--sequesterRsrc', '--keepParent',
                                    signed, archive], check=True)
                    expected = fingerprint(archive)
                require(archive.resolve() == archive and fingerprint(archive) == expected, 'Invalid ZIP')
                modes = {str(f.relative_to(signed)): stat.S_IMODE(f.lstat().st_mode)
                         for f in signed.rglob('*') if f.is_symlink()}
                record(self.root, index.name, dict(schema=1, signed=digest, archive=str(archive),
                       sha256=expected, modes=modes, signature=sig, build=new['build'], stripped=code))
            item = self.patch(pair)
            if not os.path.lexists(item):
                record(self.root, item.name, delta(original, signed))
            pair.update(index=fingerprint(index), patch=fingerprint(item))
            with tempfile.TemporaryDirectory(prefix='hanq-check-app-', dir=TMP) as work:
                self.restore(pair, Path(work), original=True)
            require(backup.inspect(original) == old and backup.inspect(signed) == new,
                    'Signing pair changed during verification')
            return pair

    def restore(self, pair, folder, original=False):
        meta = self.check(pair)
        app = extract(Path(meta['archive']), meta['sha256'], folder, meta['modes'])
        require(backup.inspect(app)['digest'] == pair['signed'] and signature(app) == meta['signature'],
                'Restored signed app does not match')
        if original:
            apply_delta(app, backup.read(self.patch(pair)))
            require(backup.inspect(app)['digest'] == pair['original'], 'Restored ad-hoc app does not match')
        return app
