#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/test-workspace.sh
hanq_compiler_session automatic "$@"
stage=$(hanq_test_stage permission-tests)
trap 'rm -rf "$stage"' EXIT
swiftc -module-cache-path "$HANQ_MODULE_CACHE" Sources/HanQ/DiagnosticArchiveFormat.swift Sources/HanQ/DiagnosticSharedStorage.swift Sources/HanQ/InputDiagnostics.swift Sources/HanQ/FreshPermissionMonitor.swift Tests/PermissionMonitor/main.swift -o "$stage/permission-tests"
for mode in revoked missing-result stalled-launch launch-error wrong-token corrupt-result result-before-error stop late directory read-error write-error deniedAX deniedPost missingAX selfPID badPID; do
  hanq_test_run "$stage/permission-tests" "$mode"
done
