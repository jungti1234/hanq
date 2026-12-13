"""Publish the pinned Sparkle dependency once per user. Never trust a cache hit."""
import fcntl
import hashlib
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile

import build_space

VERSION = '2.10.0'
SHA256 = 'c2bf58aa8387266ac179357b1415d6f2635f044da8be41042af32425dae6da0c'
NAME = f'Sparkle-{VERSION}.tar.xz'
URL = f'https://github.com/sparkle-project/Sparkle/releases/download/{VERSION}/{NAME}'
LOCAL = build_space.ROOT / '.build/dependencies' / NAME


def private_directory(path, create=True):
    if create:
        path.mkdir(mode=0o700, exist_ok=True)
    s = path.lstat()
    if (not stat.S_ISDIR(s.st_mode) or s.st_uid != os.getuid()
            or stat.S_IMODE(s.st_mode) != 0o700 or path.resolve(strict=True) != path):
        raise ValueError('Expected a private Sparkle directory: ' + str(path))


def store():
    path = build_space.sparkle_root()
    if not path.is_absolute() or path.resolve() != path:
        raise ValueError('Use a canonical absolute path for the Sparkle cache')
    if build_space.TEMP in path.parents:
        parent = build_space.TEMP / path.relative_to(build_space.TEMP).parts[0]
        if parent == path:
            raise ValueError('Use a separate directory inside a private test workspace')
        private_directory(parent, create=False)
    else:
        parent = build_space.user_caches()
        if parent not in path.parents or path.parent == parent:
            raise ValueError('Use a private subdirectory of ~/Library/Caches')
    for folder in reversed([p for p in path.parents if parent in p.parents]):
        folder.mkdir(mode=0o700, exist_ok=True)
        s = folder.lstat()
        if not stat.S_ISDIR(s.st_mode) or s.st_uid != os.getuid() or s.st_mode & 0o022:
            raise ValueError('Unsafe cache parent: ' + str(folder))
    private_directory(path)
    target = path / f'{VERSION}-{SHA256}'
    private_directory(target)
    return target


def verify(path):
    s = path.lstat()
    if (not stat.S_ISREG(s.st_mode) or s.st_uid != os.getuid() or s.st_nlink != 1
            or path.resolve() != path or s.st_mode & 0o022):
        raise ValueError('Unsafe Sparkle archive')
    digest = hashlib.sha256()
    with path.open('rb') as file:
        for part in iter(lambda: file.read(1024 * 1024), b''):
            digest.update(part)
    if digest.hexdigest() != SHA256:
        raise ValueError('Sparkle checksum mismatch: ' + str(path))


def download(path):
    if os.environ.get('HANQ_SPARKLE_OFFLINE') == '1':
        raise ValueError('No verified local Sparkle archive available offline')
    subprocess.run(['/usr/bin/curl', '-q', '--fail', '--location', '--proto', '=https',
                    '--proto-redir', '=https', '--tlsv1.2', URL, '-o', path], check=True)


def archive(root):
    path = root / NAME
    if not os.path.lexists(path):
        build_space.check([(root, 32 * build_space.MIB)])
        with tempfile.TemporaryDirectory(dir=root, prefix='download-') as stage:
            tmp = Path(stage) / NAME
            tmp.touch(mode=0o600)
            if os.path.lexists(LOCAL):
                verify(LOCAL)
                shutil.copyfile(LOCAL, tmp)
            else:
                download(tmp)
            verify(tmp)
            if os.path.lexists(path):
                raise ValueError('Sparkle archive changed during preparation')
            tmp.rename(path)
    verify(path)
    return path


def verify_payload(root, source, mask):
    """Compare every entry with the pinned tar stream, including implicit directories."""
    private_directory(root, create=False)
    expected = {}
    with tarfile.open(source, 'r|xz') as tar:
        for item in tar:
            name = Path(item.name)
            for parent in name.parents:
                if parent != Path('.'):
                    expected[parent] = (stat.S_IFDIR, 0o777 & ~mask, None)
            if item.issym():
                kind, data = stat.S_IFLNK, item.linkname
            elif item.isfile():
                kind = stat.S_IFREG
                with tar.extractfile(item) as stream:
                    data = hashlib.sha256(stream.read()).digest()
            else:
                raise ValueError('Unexpected pinned archive structure')
            expected[name] = (kind, item.mode & ~mask, data)
    for path in root.rglob('*'):
        item = expected.pop(path.relative_to(root), None)
        meta = path.lstat()
        if (not item or meta.st_uid != os.getuid() or stat.S_IFMT(meta.st_mode) != item[0]
                or stat.S_IMODE(meta.st_mode) != item[1]):
            raise ValueError('Unexpected Sparkle entry or permissions: ' + str(path))
        if stat.S_ISREG(meta.st_mode):
            if meta.st_nlink != 1 or hashlib.sha256(path.read_bytes()).digest() != item[2]:
                raise ValueError('Changed Sparkle file: ' + str(path))
        if stat.S_ISLNK(meta.st_mode) and os.readlink(path) != item[2]:
            raise ValueError('Changed Sparkle link: ' + str(path))
    if expected:
        raise ValueError('Missing Sparkle entry: ' + str(next(iter(expected))))
    if not (root / 'Sparkle.framework').is_dir() or not (root / 'LICENSE').is_file():
        raise ValueError('Missing framework or license')
    for tool in ('sign_update', 'generate_keys', 'generate_appcast'):
        if not os.access(root / 'bin' / tool, os.X_OK):
            raise ValueError('Missing Sparkle tool: ' + tool)


def payload(root, source):
    # The caller's umask affects permissions of the files later copied into the app.
    mask = os.umask(0o077)
    os.umask(mask)
    destination = root / f'payload-{mask:03o}'
    if os.path.lexists(destination):
        verify_payload(destination, source, mask)
        return destination
    build_space.check([(root, 128 * build_space.MIB)])
    with tempfile.TemporaryDirectory(dir=root, prefix='unpack-') as stage:
        tmp = Path(stage) / 'payload'
        tmp.mkdir(mode=0o700)
        subprocess.run(['/usr/bin/tar', '-xf', source, '-C', tmp], check=True)
        verify_payload(tmp, source, mask)
        if os.path.lexists(destination):
            raise ValueError('Sparkle destination changed during preparation')
        tmp.rename(destination)
    return destination


def prepare():
    build_space.check([(build_space.sparkle_root(), build_space.MIB)])
    root = store()
    fd = os.open(root / 'lock', os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    with os.fdopen(fd, 'r+b') as lock:
        s = os.fstat(fd)
        if not stat.S_ISREG(s.st_mode) or s.st_uid != os.getuid() or s.st_nlink != 1:
            raise ValueError('Invalid Sparkle lock')
        fcntl.flock(lock, fcntl.LOCK_EX)
        return payload(root, archive(root))


if __name__ == '__main__':
    try:
        print(prepare())
    except (OSError, ValueError, tarfile.TarError, subprocess.CalledProcessError) as exc:
        sys.exit(str(exc))
