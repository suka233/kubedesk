#!/bin/sh
set -eu

tests_dir=$(CDPATH='' cd "$(dirname "$0")" && pwd)
flutter=$(command -v flutter)
platform=$(xcrun --sdk macosx --show-sdk-platform-path)/Developer
frameworks="$platform/Library/Frameworks"
xctest_lib="$platform/usr/lib"
flutter_frameworks="$(dirname "$flutter")/cache/artifacts/engine/darwin-x64/FlutterMacOS.xcframework/macos-arm64_x86_64"

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
bundle="$scratch/AppFileDropTests.xctest"
mkdir -p "$bundle/Contents/MacOS"
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>AppFileDropTests</string>
  <key>CFBundleIdentifier</key><string>com.example.app-file-tests</string>
  <key>CFBundlePackageType</key><string>BNDL</string>
</dict>
</plist>
PLIST

xcrun swiftc -swift-version 5 -emit-library -module-name AppFileDropTests \
  -module-cache-path "$scratch/modules" -I "$xctest_lib" -L "$xctest_lib" \
  -F "$frameworks" -F "$flutter_frameworks" \
  -Xlinker -rpath -Xlinker "$frameworks" \
  -Xlinker -rpath -Xlinker "$xctest_lib" \
  -Xlinker -rpath -Xlinker "$flutter_frameworks" \
  "$tests_dir/../Runner/AppFileDrop.swift" "$tests_dir/AppFileDropTests.swift" \
  -o "$bundle/Contents/MacOS/AppFileDropTests"
xcrun xctest "$bundle"
