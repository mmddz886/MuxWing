#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
flutter pub get
dart analyze
flutter test --no-pub --reporter expanded
flutter build macos --release --no-pub
app='build/macos/Build/Products/Release/MDCSwitcher.app'
test -x "$app/Contents/Helpers/SwitcherCompact"
codesign --verify --strict "$app/Contents/Helpers/SwitcherCompact"
codesign --force --sign - --timestamp=none "$app/Contents/Frameworks/App.framework"
codesign --force --sign - --timestamp=none --entitlements macos/Runner/Release.entitlements "$app"
codesign --verify --deep --strict --verbose=2 "$app"
mkdir -p dist
ditto -c -k --sequesterRsrc --keepParent "$app" dist/MDCSwitcher-macOS.zip
echo "已生成 dist/MDCSwitcher-macOS.zip"
