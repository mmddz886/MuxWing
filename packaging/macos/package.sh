#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p dist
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
echo "已生成 dist/MuxWing-macOS.dmg"
