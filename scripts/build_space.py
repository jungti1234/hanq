"""Check headroom on the volumes a build will actually use. No reservations or writes."""
import os
from pathlib import Path
import pwd
import shutil

MIB = 1024 ** 2
FLOOR = 2_000_000_000
TEMP = Path('/private/tmp')
ROOT = Path(__file__).resolve().parents[1]


def user_caches():
    # Temporary HOME for an isolated build must not multiply the dependency.
    return Path(pwd.getpwuid(os.getuid()).pw_dir) / 'Library/Caches'


def sparkle_root():
    return Path(os.environ.get('HANQ_SPARKLE_CACHE', user_caches() / 'HanQ/Sparkle'))


def check(budgets):
    totals = {}
    for destination, amount in budgets:
        if amount < 0:
            raise ValueError('Negative space estimate')
        path = destination.resolve()
        while not path.exists():
            path = path.parent
        device = path.stat().st_dev
        entry = totals.setdefault(device, dict(path=str(path), growth=0))
        entry['growth'] += amount
    for entry in totals.values():
        path = entry['path']
        entry['free'] = shutil.disk_usage(path).free
        entry['required'] = FLOOR + entry['growth']
        if entry['free'] < entry['required']:
            raise ValueError(f"공간 부족 ({path}) · 현재 {entry['free']:,}바이트, "
                             f"필요 {entry['required']:,}바이트 "
                             f"(2GB + 예상 증가 {entry['growth']:,}바이트). "
                             "기존 자료를 보존하고 여유 공간 확보 후 다시 실행하세요.")
    return list(totals.values())


def preflight(mode, extra=0):
    # Observed full module cache ~348 MiB. Allow for compiler and test stages too.
    budgets = [(TEMP, (64 if mode == 'child' else 128) * MIB + extra)]
    if mode != 'child':
        dest = ROOT / '.build/hanq' if mode == 'development' else TEMP
        budgets.append((dest, 384 * MIB))
    if mode in ('candidate', 'development'):
        budgets += [(ROOT / '.build', 64 * MIB), (ROOT / 'build', 64 * MIB),
                    (sparkle_root(), 32 * MIB), (ROOT / '.build/dependencies', 128 * MIB)]
    return check(budgets)
