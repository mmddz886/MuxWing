#!/bin/bash
set -eu
cd "$PROJECT_DIR/.."
out="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers"
mkdir -p "$out"
"$FLUTTER_ROOT/bin/cache/dart-sdk/bin/dart" compile exe tool/compact.dart -o "$out/SwitcherCompact"
codesign --force --sign - --timestamp=none "$out/SwitcherCompact"
