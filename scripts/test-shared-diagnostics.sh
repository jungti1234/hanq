#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/test-workspace.sh
hanq_compiler_session automatic "$@"
for suite in SharedStorage StreamingStorage Migration; do (
    stage=$(hanq_test_stage shared-storage)
    trap 'rm -rf -- "$stage"' EXIT
    swiftc -O -D HANQ_DIAGNOSTIC_TESTING -module-cache-path "$HANQ_MODULE_CACHE" \
        Sources/HanQ/DiagnosticArchiveFormat.swift Sources/HanQ/DiagnosticSharedStorage.swift \
        Sources/HanQ/InputDiagnostics.swift Sources/HanQ/DiagnosticReview.swift \
        Tests/Support/LegacyDiagnosticFixture.swift "Tests/Diagnostics/$suite/main.swift" -o "$stage/tests"
    hanq_test_run "$stage/tests"
); done
