#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/test-workspace.sh
hanq_compiler_session automatic "$@"
stage=$(hanq_test_stage paste-shortcut)
trap 'rm -rf "$stage"' EXIT
swiftc -module-cache-path "$HANQ_MODULE_CACHE" \
  Sources/HanQ/PasteShortcut.swift Sources/HanQ/SyntheticInputMarker.swift \
  Tests/PasteShortcut/main.swift -o "$stage/tests"
hanq_test_run "$stage/tests"
