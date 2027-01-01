#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
case "${1:-}" in
  ''|--app-only) ;;
  *) echo "用法：bash packaging/macos/package.sh [--app-only]" >&2; exit 2 ;;
esac
mkdir -p build dist
source_app=build/macos/Build/Products/Release/MuxWing.app
app=dist/MuxWing.app
test -x "$source_app/Contents/MacOS/MuxWing"
test -x "$source_app/Contents/Helpers/MuxWingCompact"
codesign --verify --strict "$source_app/Contents/Helpers/MuxWingCompact"
codesign --force --sign - --timestamp=none "$source_app/Contents/Frameworks/App.framework"
codesign --force --sign - --timestamp=none --entitlements macos/Runner/Release.entitlements "$source_app"
codesign --verify --deep --strict "$source_app"
stage=$(mktemp -d "$PWD/build/package-app.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
ditto "$source_app" "$stage/MuxWing.app"
codesign --verify --deep --strict "$stage/MuxWing.app"
if [ -e "$app" ] || [ -L "$app" ]; then
  mv "$app" "$stage/previous.app"
fi
if ! mv "$stage/MuxWing.app" "$app"; then
  if [ -e "$stage/previous.app" ] || [ -L "$stage/previous.app" ]; then
    mv "$stage/previous.app" "$app"
  fi
  exit 1
fi
rm -rf "$stage"
trap - EXIT
echo "已更新 $PWD/$app"
if [ "${1:-}" = --app-only ]; then exit 0; fi
python3 -m venv build/dmg-venv
build/dmg-venv/bin/python -m pip install --disable-pip-version-check \
  dmgbuild==1.6.7 ds-store==1.3.4 mac-alias==2.2.4
swift -module-cache-path build/swift-cache packaging/macos/background.swift
dmg=build/MuxWing-macOS.dmg
build/dmg-venv/bin/dmgbuild -s packaging/macos/dmg.py MuxWing "$dmg"
hdiutil verify "$dmg"
mount=$(mktemp -d "$PWD/build/dmg-check.XXXXXXXX")
trap 'rmdir "$mount"' EXIT
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mount" "$dmg"
trap 'hdiutil detach "$mount" && rmdir "$mount"' EXIT
test -x "$mount/MuxWing.app/Contents/MacOS/MuxWing"
test -x "$mount/MuxWing.app/Contents/Helpers/MuxWingCompact"
test "$(readlink "$mount/Applications")" = /Applications
test -s "$mount/.DS_Store"
test -s "$mount/.background.tiff"
codesign --verify --deep --strict "$mount/MuxWing.app"
hdiutil detach "$mount"
trap - EXIT
rmdir "$mount"
mv -f "$dmg" dist/MuxWing-macOS.dmg
zip=build/MuxWing-macOS.zip
ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"
check=$(mktemp -d "$PWD/build/zip-check.XXXXXXXX")
trap 'rm -rf "$check"' EXIT
ditto -x -k "$zip" "$check"
codesign --verify --deep --strict "$check/MuxWing.app"
diff -qr --no-dereference "$app" "$check/MuxWing.app"
mv -f "$zip" dist/MuxWing-macOS.zip
echo "安装包目录：$PWD/dist"
echo "已更新 MuxWing.app、MuxWing-macOS.dmg、MuxWing-macOS.zip"
