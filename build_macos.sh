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
swiftc -parse-as-library macos/Runner/Core/PanelMotion.swift \
  test/window_layout_check.swift -o build/MuxWingWindowLayoutCheck
build/MuxWingWindowLayoutCheck
flutter build macos --release --no-pub
bash packaging/macos/package.sh
