#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/hanq/module-cache
stage=$(mktemp -d /private/tmp/hanq-selected-text.XXXXXX)
trap 'rm -rf "$stage"' EXIT
swiftc -module-cache-path .build/hanq/module-cache Tools/AXReplacementTest/SelectedTextReplacement.swift Tests/SelectedTextReplacement/main.swift -o "$stage/tests"
"$stage/tests"
