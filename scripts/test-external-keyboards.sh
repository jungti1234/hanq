#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/test-workspace.sh
hanq_compiler_session automatic "$@"
stage=$(hanq_test_stage external-keyboards)
trap 'rm -rf "$stage"' EXIT
swiftc -module-cache-path "$HANQ_MODULE_CACHE" Sources/HanQ/ExternalKeyboard*.swift Tests/ExternalKeyboard/main.swift -o "$stage/tests"
cp Resources/HanQ-Logo.png "$stage/HanQ-Logo.png"
hanq_test_run "$stage/tests" "$@"
if [[ -f "$stage/external-keyboard-setup.png" ]]; then
    mkdir -p .build/hanq
    cp "$stage/external-keyboard-setup.png" .build/hanq/external-keyboard-setup.png
fi
