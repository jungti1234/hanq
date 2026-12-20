#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/test-workspace.sh
hanq_compiler_session test "$@"
stage=$(hanq_test_stage input-recorder)
trap 'rm -rf "$stage"' EXIT
swiftc -module-cache-path "$HANQ_MODULE_CACHE" Sources/HanQ/DiagnosticArchiveFormat.swift Tools/InputTestRecorder/RecorderCore.swift Tests/InputTestRecorder/main.swift -o "$stage/tests"
hanq_test_run "$stage/tests" --write-fixtures
swiftc -module-cache-path "$HANQ_MODULE_CACHE" Sources/HanQ/DiagnosticArchiveFormat.swift Tools/InputTestRecorder/RecorderCore.swift Tests/InputTestRecorder/TraceCompatibility/main.swift -o "$stage/trace"
hanq_test_run "$stage/trace" legacy.json focus.json shared.json
status=0
hanq_test_run "$stage/trace" 2>/dev/null || status=$?
[[ "$status" == 64 ]]
