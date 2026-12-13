#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/test-workspace.sh
hanq_compiler_session automatic "$@"
stage=$(hanq_test_stage temporary-pasteboard)
trap 'rm -rf "$stage"' EXIT
swiftc -module-cache-path "$HANQ_MODULE_CACHE" Sources/HanQ/TemporaryPasteboard.swift Tests/TemporaryPasteboard/main.swift -o "$stage/tests"
hanq_test_run "$stage/tests"
