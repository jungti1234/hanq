#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="${1:-build/ax-replacement-test}"
destination="$out/HanQ AX Replacement Test.app"
[[ ! -e "$destination" ]] || { echo "기존 시험 앱을 덮어쓰지 않습니다: $destination" >&2; exit 1; }
mkdir -p "$out" .build/hanq/module-cache
stage=$(mktemp -d "$out/.ax-build.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/HanQ AX Replacement Test.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Tools/AXReplacementTest/fixture.html "$app/Contents/Resources/fixture.html"
swiftc -target arm64-apple-macosx13.0 -module-cache-path .build/hanq/module-cache Tools/AXReplacementTest/SelectedTextReplacement.swift Tools/AXReplacementTest/main.swift -o "$app/Contents/MacOS/HanQAXReplacementTest"
python3 - "$app" <<'PY'
import plistlib, pathlib, sys
app=pathlib.Path(sys.argv[1])
(app/'Contents/Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier':'taek.in.hanq.ax-replacement-test','CFBundleName':'HanQ AX Replacement Test','CFBundleExecutable':'HanQAXReplacementTest','CFBundlePackageType':'APPL','CFBundleShortVersionString':'1.0','CFBundleVersion':'13','LSMinimumSystemVersion':'13.0'}))
PY
codesign --force --sign "${HANQ_SIGNING_IDENTITY:--}" "$app"
codesign --verify --strict "$app"
mv "$app" "$destination"
printf '%s\n' "$PWD/$destination"
