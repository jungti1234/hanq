#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/test-workspace.sh
stage=$(hanq_test_stage basic-monitor-metrics)
trap 'rm -rf "$stage"' EXIT
swiftc -O -whole-module-optimization -module-cache-path .build/hanq/module-cache Sources/HanQ/BasicMonitorMetrics.swift Tests/BasicMonitorMetrics/main.swift -o "$stage/tests"
"$stage/tests"
python3 Tests/BasicMonitorMetrics/test_controls.py "$stage/tests" "$stage"
