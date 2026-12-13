#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/test-workspace.sh
hanq_compiler_session automatic "$@"
stage=$(hanq_test_stage selection-source-switch)
trap 'rm -rf "$stage"' EXIT
swiftc -module-cache-path "$HANQ_MODULE_CACHE" Sources/HanQ/InputSourceAccess.swift Sources/HanQ/SelectionPreservingSourceSwitch.swift Tests/SelectionSourceSwitch/main.swift -o "$stage/tests"
hanq_test_run "$stage/tests"
