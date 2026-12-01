#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/dist"

app="Bowwow THSR TouchBar.app"
zip="Bowwow-THSR-TouchBar-v1.2-universal.zip"
binary="$app/Contents/MacOS/BowwowTHSRTouchBar"
xcrun lipo "$binary" -verify_arch arm64 x86_64
plutil -lint "$app/Contents/Info.plist"
codesign --verify --deep --strict --all-architectures --verbose=2 "$app"

scratch=$(mktemp -d "$PWD/.package.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
ditto -c -k --sequesterRsrc --keepParent "$app" "$scratch/$zip"
ditto -x -k "$scratch/$zip" "$scratch/expanded"
codesign --verify --deep --strict --all-architectures --verbose=2 "$scratch/expanded/$app"
xcrun lipo "$scratch/expanded/$binary" -verify_arch arm64 x86_64

(cd "$scratch" && shasum -a 256 "$zip" > "$zip.sha256")
mv -f "$scratch/$zip" "$scratch/$zip.sha256" .
shasum -a 256 -c "$zip.sha256"
