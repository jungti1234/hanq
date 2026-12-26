#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/test-workspace.sh
hanq_compiler_session automatic "$@"
stage=$(hanq_test_stage switch-barrier)
trap 'rm -rf "$stage"' EXIT
swiftc -D HANQ_DIAGNOSTIC_TESTING Sources/HanQ/KeyboardStateMirror.swift -module-cache-path "$HANQ_MODULE_CACHE" Sources/HanQ/InputFocusAccess.swift Sources/HanQ/InputDeliveryOrigin.swift Sources/HanQ/InputSourceAccess.swift Sources/HanQ/PhysicalLetterKeys.swift Sources/HanQ/Mismatch*.swift Sources/HanQ/OnsetInputGate.swift Sources/HanQ/OnsetSafetyDiagnostics.swift Sources/HanQ/SyntheticInputMarker.swift Sources/HanQ/DiagnosticArchiveFormat.swift Sources/HanQ/DiagnosticSharedStorage.swift Sources/HanQ/InputDiagnostics.swift Sources/HanQ/CommandFilter.swift Sources/HanQ/JamoComposer.swift Sources/HanQ/KoreanKeyboardLayout.swift Sources/HanQ/SourceSwitchBarrier.swift Sources/HanQ/SafariInputActivation.swift Tests/SourceSwitchBarrier/*.swift -o "$stage/tests"
hanq_test_run "$stage/tests"

# Run the real menu route against scripted system calls, one failure at a time.
clang -c Tests/SourceSwitchBarrier/MenuRoute/menu.c -o "$stage/menu.o"
swiftc -module-cache-path "$HANQ_MODULE_CACHE" Sources/HanQ/FocusedSourceSwitch.swift Tests/SourceSwitchBarrier/MenuRoute/*.swift "$stage/menu.o" -o "$stage/menu-route"
hanq_test_run "$stage/menu-route"

# Keep the manual-conversion history regression in ordinary build checks.
bash scripts/test-manual-edit-boundary.sh

# Preserve normal post-edit composition alongside existing recovery tests.
bash scripts/test-deletion-composition.sh
