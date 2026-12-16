#!/usr/bin/env python3
"""Record content identity without secrets or private documents."""
import hashlib
import json
import subprocess
import sys
from pathlib import Path


def source_hashes():
    paths = set(Path('Sources').rglob('*.m')) | set(Path('Sources').rglob('*.swift')) | set(Path('Resources').rglob('*'))
    paths |= {Path('LICENSE'), Path('version.env'), Path('updates/config.json'),
              Path('scripts/build-app.sh'), Path('scripts/configure-updates.py'),
              Path('scripts/prepare-sparkle.sh'), Path('scripts/build-manifest.py'),
              Path('scripts/compiler_session.py'), Path('scripts/test-workspace.sh'),
              Path('scripts/sparkle_cache.py'), Path('scripts/build_space.py'),
              Path('scripts/app_backups.py'), Path('scripts/sign-app.py')}
    return {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(paths) if p.is_file() and p.name != '.DS_Store'}


if __name__ == '__main__':
    output = Path(sys.argv[1])
    data = {'schemaVersion': 1, 'development': sys.argv[2] == 'true',
            'swiftOptimization': [] if sys.argv[2] == 'true' else ['-O', '-whole-module-optimization'],
            'sourceCommit': subprocess.check_output(['git', 'rev-parse', 'HEAD'], text=True).strip(),
            'sourceSHA256': source_hashes()}
    output.write_text(json.dumps(data, indent=2) + '\n')
