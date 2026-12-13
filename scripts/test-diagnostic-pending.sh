#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/test-workspace.sh
hanq_compiler_session test "$@"
stage=$(hanq_test_stage diagnostic-pending)
swiftc -D HANQ_DIAGNOSTIC_TESTING -module-cache-path "$HANQ_MODULE_CACHE" Sources/HanQ/DiagnosticArchiveFormat.swift Tests/Support/LegacyDiagnosticFixture.swift Sources/HanQ/InputDiagnostics.swift Sources/HanQ/DiagnosticSharedStorage.swift Sources/HanQ/DiagnosticReview.swift Tests/Diagnostics/PendingRecovery/main.swift -o "$stage/tests"
hanq_test_run "$stage/tests"
printf 'Pending recovery artifacts: %s\n' "$stage"
