#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

mode=${1:-universal}
case "$mode" in
    universal) architectures=(x86_64 arm64) ;;
    x86_64|arm64) architectures=("$mode") ;;
    *) echo "Usage: $0 [universal|arm64|x86_64]" >&2; exit 2 ;;
esac

mkdir -p dist
scratch=$(mktemp -d "$PWD/dist/.build.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
app="$scratch/Bowwow THSR TouchBar.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
binary="$app/Contents/MacOS/BowwowTHSRTouchBar"
sdk=$(xcrun --sdk macosx --show-sdk-path)
slices=()
for architecture in "${architectures[@]}"; do
    minimum=10.15
    if [[ "$architecture" == arm64 ]]; then minimum=11.0; fi
    slice="$scratch/$architecture"
    xcrun --sdk macosx swiftc -sdk "$sdk" -target "$architecture-apple-macosx$minimum" \
        -O -whole-module-optimization -module-name BowwowTHSRTouchBar Sources/*.swift -o "$slice"
    slices+=("$slice")
done

if [[ "$mode" == universal ]]; then
    xcrun lipo -create "${slices[@]}" -output "$binary"
else
    mv "${slices[0]}" "$binary"
fi
cp Resources/Info.plist "$app/Contents/Info.plist"
if [[ "$mode" == arm64 ]]; then
    /usr/libexec/PlistBuddy -c 'Set :LSMinimumSystemVersion 11.0' "$app/Contents/Info.plist"
fi
if [[ "$mode" != universal ]]; then
    /usr/libexec/PlistBuddy -c 'Delete :LSMinimumSystemVersionByArchitecture' "$app/Contents/Info.plist"
fi
cp LICENSE "$app/Contents/Resources/LICENSE"
mkdir "$scratch/AppIcon.iconset"
xcrun swiftc Sources/PixelTrain.swift Resources/GenerateIcon.swift -o "$scratch/generate-icon"
"$scratch/generate-icon" "$scratch/AppIcon.iconset"
iconutil --convert icns --output "$app/Contents/Resources/AppIcon.icns" "$scratch/AppIcon.iconset"
plutil -lint "$app/Contents/Info.plist"

identity=${CODESIGN_IDENTITY:--}
if [[ "$identity" == "-" ]]; then
    codesign --force --sign - "$app"
else
    codesign --force --sign "$identity" --options runtime --timestamp "$app"
fi
codesign --verify --deep --strict --all-architectures --verbose=2 "$app"
file "$binary"
xcrun lipo -archs "$binary"

destination="dist/Bowwow THSR TouchBar.app"
if [[ "$mode" != universal ]]; then
    mkdir -p "dist/$mode"
    destination="dist/$mode/Bowwow THSR TouchBar.app"
fi
if [[ -e "$destination" ]]; then mv "$destination" "$scratch/previous.app"; fi
if ! mv "$app" "$destination"; then
    if [[ -e "$scratch/previous.app" ]]; then mv "$scratch/previous.app" "$destination"; fi
    exit 1
fi
printf 'Built and signed %s\n' "$destination"
