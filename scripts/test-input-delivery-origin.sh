#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/test-workspace.sh
hanq_compiler_session automatic "$@"
stage=$(hanq_test_stage input-origin)
trap 'rm -rf "$stage"' EXIT
swiftc Sources/HanQ/KeyboardStateMirror.swift -module-cache-path "$HANQ_MODULE_CACHE" Sources/HanQ/InputDeliveryOrigin.swift Tests/InputDeliveryOrigin/main.swift -o "$stage/tests"
hanq_test_run "$stage/tests"
