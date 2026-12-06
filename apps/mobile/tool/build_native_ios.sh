#!/bin/sh
set -eu
repository=$(CDPATH= cd -- "${SRCROOT}/../../.." && pwd)
case "${PLATFORM_NAME}" in
  iphonesimulator) target=aarch64-apple-ios-sim ;;
  iphoneos) target=aarch64-apple-ios ;;
  *) exit 0 ;;
esac
export PATH="${HOME}/.cargo/bin:${PATH}"
cd "$repository"
cargo build -p kd-flutter --target "$target"
output="${TARGET_BUILD_DIR}/${FRAMEWORKS_FOLDER_PATH}/KdCore.framework"
mkdir -p "$output"
cp "${CARGO_TARGET_DIR:-target}/$target/debug/libkd_flutter.dylib" "$output/KdCore"
install_name_tool -id '@rpath/KdCore.framework/KdCore' "$output/KdCore"
cat > "$output/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.usekube.kubedesk.core</string>
<key>CFBundleName</key><string>KdCore</string>
<key>CFBundleExecutable</key><string>KdCore</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleShortVersionString</key><string>${FLUTTER_BUILD_NAME:-0.1.1}</string>
<key>CFBundleVersion</key><string>${FLUTTER_BUILD_NUMBER:-2}</string>
<key>MinimumOSVersion</key><string>13.0</string>
</dict></plist>
PLIST
if [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]; then
  codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" "$output"
fi
