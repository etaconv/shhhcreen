#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app=build/Shhhcreen.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" build/Shhhcreen.iconset
swiftc -O -target arm64-apple-macos13.0 Shhhcreen.swift -o "$app/Contents/MacOS/Shhhcreen"
swift Icon.swift
iconutil -c icns build/Shhhcreen.iconset -o "$app/Contents/Resources/Shhhcreen.icns"
cp Info.plist "$app/Contents/"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
"$app/Contents/MacOS/Shhhcreen" --self-test
# A Nix build runs outside the logged-in user's WindowServer session.
if [[ "${1:-}" != "--headless" ]]; then
  "$app/Contents/MacOS/Shhhcreen" --check
fi
