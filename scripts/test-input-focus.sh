#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/test-workspace.sh
stage=$(hanq_test_stage focus)
trap 'rm -rf "$stage"' EXIT
swiftc Sources/HanQ/BasicMonitorMetrics.swift -module-cache-path .build/hanq/module-cache Sources/HanQ/InputFocusAccess.swift Tests/InputFocus/*.swift -o "$stage/tests"
hanq_test_run "$stage/tests"
