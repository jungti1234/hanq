#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/test-workspace.sh
hanq_compiler_session development "$@"
mkdir -p .build/hanq/tools
binary=.build/hanq/tools/policy-tool
if [[ ! -x "$binary" || Tools/UpdatePolicy/main.swift -nt "$binary" || Sources/HanQ/UpdatePolicy.swift -nt "$binary" ]]; then
  swiftc -module-cache-path "$HANQ_MODULE_CACHE" Sources/HanQ/UpdatePolicy.swift Tools/UpdatePolicy/main.swift -o "$binary"
fi
exec "$binary" "$@"
