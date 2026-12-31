#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/test-workspace.sh
hanq_compiler_session automatic "$@"
stage=$(hanq_test_stage recovery-tests)
trap 'rm -rf "$stage"' EXIT
swiftc -module-cache-path "$HANQ_MODULE_CACHE" Sources/HanQ/DiagnosticArchiveFormat.swift Sources/HanQ/DiagnosticSharedStorage.swift Sources/HanQ/InputDiagnostics.swift Sources/HanQ/PermissionRecovery.swift Tests/Recovery/main.swift -o "$stage/recovery-tests"
python3 - "$stage/recovery-tests" <<'PY'
import os, pathlib, subprocess, sys, tempfile, time
with tempfile.TemporaryDirectory(prefix='hanq-recovery-test-', dir='/private/tmp') as directory:
    for mode in ('requested', 'normal-exit', 'loop-blocked', 'reauthorized', 'duplicate'):
        marker = pathlib.Path(directory) / mode
        env = dict(os.environ, HANQ_TEST_RELAUNCH_LOG=str(marker))
        subprocess.run([sys.argv[1], mode], env=env, cwd=directory, timeout=5, check=True)
        expected = mode in ('requested', 'reauthorized')
        end = time.monotonic() + (3 if expected else 0.5)
        while time.monotonic() < end and not marker.exists():
            time.sleep(0.02)
        assert marker.exists() == expected, mode
        if expected:
            assert marker.read_text() == 'relaunched\n', mode
        subprocess.run([sys.argv[1], 'lock-check'], env=env, cwd=directory, timeout=3, check=True)
        print('PASS: permission recovery', mode)
PY

# Recovery launch and reauthorization journal. No real permission calls.
swiftc -module-cache-path "$HANQ_MODULE_CACHE" \
    Sources/HanQ/DiagnosticArchiveFormat.swift Sources/HanQ/DiagnosticSharedStorage.swift \
    Sources/HanQ/InputDiagnostics.swift Sources/HanQ/PermissionRecovery.swift Sources/HanQ/DiagnosticReview.swift \
    Tests/Diagnostics/PermissionRecovery/main.swift -o "$stage/permission-diagnostics"
hanq_test_run "$stage/permission-diagnostics" ordinary
hanq_test_run "$stage/permission-diagnostics" similar-flag --permission-recovery-test
hanq_test_run "$stage/permission-diagnostics" retry
for mode in already-allowed waiting restored enabled concurrent suspended; do
    hanq_test_run "$stage/permission-diagnostics" "$mode" --permission-recovery
done
