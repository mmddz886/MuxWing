#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
flutter pub get
dart analyze
flutter test --no-pub --reporter expanded
mkdir -p build
swiftc -parse-as-library $(find macos/Runner/Core -name '*.swift' ! -name PanelMotion.swift) \
  test/upgrade_check.swift -o build/MuxWingUpgradeCheck
build/MuxWingUpgradeCheck
flutter build macos --release --no-pub
app='build/macos/Build/Products/Release/MuxWing.app'
test -x "$app/Contents/Helpers/MuxWingCompact"
codesign --verify --strict "$app/Contents/Helpers/MuxWingCompact"
codesign --force --sign - --timestamp=none "$app/Contents/Frameworks/App.framework"
codesign --force --sign - --timestamp=none --entitlements macos/Runner/Release.entitlements "$app"
codesign --verify --deep --strict --verbose=2 "$app"
bash packaging/macos/package.sh
zip=dist/MuxWing-macOS.zip
ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"
check=$(mktemp -d "$PWD/build/zip-check.XXXXXXXX")
trap 'rm -rf "$check"' EXIT
ditto -x -k "$zip" "$check"
codesign --verify --deep --strict "$check/MuxWing.app"
diff -qr --no-dereference "$app" "$check/MuxWing.app"
echo "已生成 $zip"
