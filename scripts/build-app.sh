#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source version.env
if [[ ! "$APP_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ || ! "$BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]]; then
  echo 'version.env의 APP_VERSION 또는 BUILD_NUMBER가 잘못되었습니다.' >&2
  exit 1
fi
if [[ ! "$RELEASE_VERSION" =~ ^([0-9]+\.[0-9]+\.[0-9]+)(-beta\.[1-9][0-9]*)?$ ]] || [[ "${BASH_REMATCH[1]}" != "$APP_VERSION" ]]; then
  echo 'RELEASE_VERSION은 APP_VERSION 또는 APP_VERSION-beta.N 형식이어야 합니다.' >&2
  exit 1
fi
if [[ "${1:-}" == --print-version && $# -eq 1 ]]; then
  printf '%s (%s)\n' "$RELEASE_VERSION" "$BUILD_NUMBER"
  exit 0
fi
compiler=(swiftc)
cache_mode=development
for option in "$@"; do
  if [[ "$option" == --candidate ]]; then cache_mode=candidate; fi
done
if [[ "$cache_mode" == development && -z "${HANQ_TEST_SESSION+x}" && "${HANQ_DEVELOPMENT_ROOT:-}" != "$PWD" ]]; then
  exec python3 -B scripts/compiler_session.py --mode development --final -- bash scripts/build-app.sh "$@"
fi
source scripts/test-workspace.sh
hanq_compiler_session "$cache_mode" "$@"
lane=normal
output=build/HanQ.app
development=false
signing_identity="${HANQ_SIGNING_IDENTITY:--}"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --development) development=true; shift ;;
    --candidate) lane=candidate; output=build/candidate/HanQ.app; shift ;;
    --signing-identity) signing_identity="${2:?인증서 SHA-1 지문이 필요합니다.}"; shift 2 ;;
    *) echo '사용법: bash scripts/build-app.sh [--print-version | --development | --candidate] [--signing-identity SHA1]' >&2; exit 1 ;;
  esac
done
if [[ "$signing_identity" != - && ! "$signing_identity" =~ ^[0-9a-fA-F]{40}$ ]]; then
  echo '서명 인증서는 40자리 SHA-1 지문을 지정하세요.' >&2
  exit 1
fi
if $development; then
  compiler+=(-D HANQ_DEVELOPMENT)
else
  # Keep runtime safety checks while optimizing the production input paths.
  compiler+=(-O -whole-module-optimization)
fi
macos_minimum=13.0
build_arch=arm64
swift_target="${build_arch}-apple-macosx${macos_minimum}"
sparkle=$(bash scripts/prepare-sparkle.sh)
compiler+=(-F "$sparkle" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
process_status=0
if [[ "$output" == build/HanQ.app ]]; then
  pgrep -x HanQ >/dev/null || process_status=$?
else
  # Match the candidate executable only; the installed app may keep running.
  pgrep -f "^$PWD/$output/Contents/MacOS/HanQ([[:space:]]|$)" >/dev/null || process_status=$?
fi
if [[ $process_status -gt 1 ]]; then
  echo '실행 프로세스를 확인할 수 없어 교체를 중단합니다.' >&2
  exit 1
fi
if [[ $process_status -eq 0 ]]; then
  echo '한Q를 종료한 뒤 다시 빌드하세요. 실행 중인 앱은 교체하지 않습니다.' >&2
  exit 1
fi
mkdir -p .build/hanq "$(dirname "$output")"
stage=$(mktemp -d "$PWD/.build/hanq/stage.XXXXXX")
test_stage=$(hanq_test_stage core)
trap 'rm -rf "$stage" "$test_stage"' EXIT
app="$stage/HanQ.app"
python3 -B scripts/app_backups.py prepare --stage "$stage" --lane "$lane"
runtime_resources=(HanQ.icns HanQ-MenuBar-Template.pdf HanQ-Logo.png)
for resource in "${runtime_resources[@]}"; do
  if [[ ! -f "Resources/$resource" ]]; then
    echo "앱 리소스가 없습니다: Resources/$resource" >&2
    exit 1
  fi
done
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
clang -target "$swift_target" -fobjc-arc -fblocks -O2 -Wno-deprecated-declarations -c Sources/HanQ/InputMenuActivation.m -o "$test_stage/InputMenuActivation.o"
"${compiler[@]}" -target "$swift_target" -module-cache-path "$HANQ_MODULE_CACHE" Sources/HanQ/*.swift "$test_stage/InputMenuActivation.o" -framework Carbon -framework AppKit -o "$app/Contents/MacOS/HanQ"
mkdir -p "$app/Contents/Frameworks"
ditto "$sparkle/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
cp "$sparkle/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"
# Keep editable artwork in the repository, outside the distributed bundle.
for resource in "${runtime_resources[@]}"; do
  cp "Resources/$resource" "$app/Contents/Resources/"
done
cp LICENSE "$app/Contents/Resources/LICENSE.txt"
swiftc -target "$swift_target" -module-cache-path "$HANQ_MODULE_CACHE" Sources/HanQ/JamoComposer.swift Sources/HanQ/KoreanKeyboardLayout.swift Sources/HanQ/HanjaReplacement.swift Sources/HanQ/CommandFilter.swift Sources/HanQ/InputSourceObserver.swift Tests/main.swift -o "$test_stage/filter-tests"
mkdir -p "$test_stage/Tests/MismatchRecovery"
cp Tests/MismatchRecovery/NativeLayoutExpectations.json "$test_stage/Tests/MismatchRecovery/"
(cd "$test_stage"; ./filter-tests)
bash scripts/test-hanja-candidates.sh
bash scripts/test-external-keyboards.sh
bash scripts/test-paste-shortcut.sh
bash scripts/test-temporary-pasteboard.sh
bash scripts/test-input-focus.sh
bash scripts/test-input-delivery-origin.sh
bash scripts/test-keyboard-state-mirror.sh
bash scripts/test-selection-source-switch.sh
bash scripts/test-source-switch-barrier.sh
bash scripts/test-source-evidence.sh
bash scripts/test-onset-recovery.sh
bash scripts/test-mismatch-recovery.sh
bash scripts/test-diagnostics.sh
bash scripts/test-shared-diagnostics.sh
bash scripts/test-diagnostic-applications.sh
bash scripts/test-diagnostic-review.sh
bash scripts/test-diagnostic-status.sh
bash scripts/test-lifecycle.sh
bash scripts/test-status-item.sh
bash scripts/test-watchdog.sh
bash scripts/test-permission-monitor.sh
bash scripts/test-recovery.sh
bash scripts/test-update-policy.sh
cat > "$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>HanQ</string>
<key>CFBundleIdentifier</key><string>taek.in.hanq</string>
<key>CFBundleName</key><string>HanQ</string>
<key>CFBundleDisplayName</key><string>한Q</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$APP_VERSION</string>
<key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
<key>HanQReleaseVersion</key><string>$RELEASE_VERSION</string>
<key>LSMinimumSystemVersion</key><string>$macos_minimum</string>
<key>LSUIElement</key><true/>
<key>CFBundleIconFile</key><string>HanQ.icns</string>
<key>NSHumanReadableCopyright</key><string>© 2026 Taek In Jung</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>NSHighResolutionCapable</key><true/>
<key>InputMethodServerControllerClass</key><string>HanQCandidateInputController</string>
<key>InputMethodConnectionName</key><string>taek.in.hanq.candidates</string>
<key>CFBundleAllowMixedLocalizations</key><true/>
</dict></plist>
EOF
python3 scripts/configure-updates.py "$app/Contents/Info.plist"
python3 scripts/build-manifest.py "$app/Contents/Resources/HanQBuild.json" "$development"
plutil -lint "$app/Contents/Info.plist"
python3 scripts/sign-app.py "$app" --identity "$signing_identity"
codesign --verify --deep --strict "$app"
cmp LICENSE "$app/Contents/Resources/LICENSE.txt"
python3 -B scripts/app_backups.py publish --stage "$stage" --lane "$lane"
echo "Built $PWD/$output · $RELEASE_VERSION ($BUILD_NUMBER) · macOS $macos_minimum+ · $build_arch"
