#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
sparkle=$(bash scripts/prepare-sparkle.sh)
source scripts/test-workspace.sh
stage=$(hanq_test_stage update-integration)
trap 'rm -rf "$stage"' EXIT
root="$stage"
mkdir -p "$root" .build/hanq/module-cache
app="$root/HanQ Update Tests.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
sed '/^\/\/ MARK: Executable entry/,$d' Sources/HanQ/main.swift > "$root/AppDelegate.swift"
sources=()
for source in Sources/HanQ/*.swift; do
  [[ "$source" == Sources/HanQ/main.swift ]] || sources+=("$source")
done
swiftc -module-cache-path .build/hanq/module-cache -F "$sparkle" -framework Sparkle \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  "${sources[@]}" "$root/AppDelegate.swift" Tests/UpdateIntegration/main.swift -o "$app/Contents/MacOS/HanQUpdateTests"
ditto "$sparkle/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
# Ephemeral test key; never access production signing keys or publish a restriction.
swiftc -module-cache-path .build/hanq/module-cache Sources/HanQ/UpdatePolicy.swift Tests/UpdateIntegration/fixtures.swift -o "$root/make-fixtures"
"$root/make-fixtures" "$app"
codesign --force --sign - "$app"
if [[ "${1:-}" == --verify-failures ]]; then
    for mode in unexpected-probe missing-fixture; do
        (
            run=$(hanq_test_stage update-failure)
            trap 'rm -rf "$run"' EXIT
            cd "$run"
            test_app="$run/HanQ Update Tests.app"
            ditto "$app" "$test_app"
            arguments=()
            if [[ "$mode" == unexpected-probe ]]; then
                arguments=(--permission-probe "$run/unused")
                expected="update fixture cannot run as a permission-probe app"
            else
                mv "$test_app/Contents/Resources/required.json" "$run/required.json"
                codesign --force --sign - "$test_app"
                expected="update fixture data unavailable"
            fi
            mkdir -m 700 "$run/home" "$run/tmp"
            status=0
            HOME="$run/home" CFFIXED_USER_HOME="$run/home" TMPDIR="$run/tmp" \
                "$test_app/Contents/MacOS/HanQUpdateTests" ${arguments[@]+"${arguments[@]}"} >"$run/result" 2>&1 || status=$?
            [[ "$status" == 1 ]]
            rg -q --fixed-strings "$expected" "$run/result"
            echo "PASS: update fixture refused $mode"
        )
    done
else
    hanq_test_run "$app/Contents/MacOS/HanQUpdateTests" "$@"
fi
