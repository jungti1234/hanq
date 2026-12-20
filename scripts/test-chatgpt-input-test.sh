#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/test-workspace.sh
hanq_compiler_session test "$@"
stage=$(hanq_test_stage auto-input)
trap 'rm -rf "$stage"' EXIT
swiftc -module-cache-path "$HANQ_MODULE_CACHE" Sources/HanQ/PhysicalLetterKeys.swift Sources/HanQ/JamoComposer.swift Sources/HanQ/KoreanKeyboardLayout.swift Tools/InputTestRecorder/AutoInputEngine.swift Tools/InputTestRecorder/AutoInputCases.swift Tests/InputTestRecorder/AutoEngine/main.swift -o "$stage/tests"
hanq_test_run "$stage/tests"
swiftc -module-cache-path "$HANQ_MODULE_CACHE" Sources/HanQ/DiagnosticArchiveFormat.swift Tools/InputTestRecorder/RecorderCore.swift Tools/InputTestRecorder/RecorderConnectionPolicy.swift Tests/InputTestRecorder/Connection/main.swift -o "$stage/connection-tests"
hanq_test_run "$stage/connection-tests"
python3 -B Tests/InputTestRecorder/test_auto_summary.py
