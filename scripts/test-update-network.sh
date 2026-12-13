#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/test-workspace.sh
hanq_compiler_session test "$@"
stage=$(hanq_test_stage update-network)
trap 'rm -rf "$stage"' EXIT
swiftc -module-cache-path "$HANQ_MODULE_CACHE" Sources/HanQ/UpdatePolicy.swift Sources/HanQ/UpdatePolicyClient.swift Tests/UpdateNetwork/main.swift -o "$stage/network-tests"
mkdir -p "$stage/updates"
cp updates/config.json "$stage/updates/"
hanq_test_run "$stage/network-tests"
