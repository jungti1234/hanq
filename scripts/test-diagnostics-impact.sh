#!/bin/bash
# Explicit performance comparison; run outside the restricted AppKit sandbox.
# Product callbacks + injected snapshots only. No actual keys, AX reads or source changes.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/test-workspace.sh
hanq_compiler_session test "$@"
stage=$(hanq_test_stage diagnostics-impact)
trap 'rm -rf "$stage"' EXIT
output="${1:-.build/hanq/diagnostics-impact-$(date +%Y%m%d-%H%M%S)}"
# A prior low-space stop belongs to that fixture, never to a fresh comparison.
# Use a fresh preferences domain and leave the real capacity checks enabled.
executable="$stage/impact-tests-${stage##*.}"
compare_options=(--executable "$executable" --output "$output")
if [[ "${2:-}" == --capture-only ]]; then compare_options+=(--capture-only)
elif [[ $# -gt 1 ]]; then echo 'usage: test-diagnostics-impact.sh [output] [--capture-only]' >&2; exit 2; fi
swiftc Tests/Support/LegacyDiagnosticFixture.swift -D HANQ_DIAGNOSTIC_TESTING -O -whole-module-optimization -D HANQ_DIAGNOSTIC_TESTING -target arm64-apple-macosx13.0 -module-cache-path "$HANQ_MODULE_CACHE" Sources/HanQ/KeyboardStateMirror.swift Sources/HanQ/InputFocusAccess.swift Sources/HanQ/InputDeliveryOrigin.swift Sources/HanQ/InputSourceAccess.swift Sources/HanQ/PhysicalLetterKeys.swift Sources/HanQ/Mismatch*.swift Sources/HanQ/OnsetInputGate.swift Sources/HanQ/OnsetSafetyDiagnostics.swift Sources/HanQ/SyntheticInputMarker.swift Sources/HanQ/DiagnosticArchiveFormat.swift Sources/HanQ/DiagnosticSharedStorage.swift Sources/HanQ/InputDiagnostics.swift Sources/HanQ/CommandFilter.swift Sources/HanQ/JamoComposer.swift Sources/HanQ/KoreanKeyboardLayout.swift Tests/Diagnostics/Impact/main.swift -o "$executable"
python3 -B Tests/Diagnostics/Impact/compare.py "${compare_options[@]}"
