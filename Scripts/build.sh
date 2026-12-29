#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
build="$(mktemp -d "${TMPDIR:-/tmp}/LingoDock.XXXXXXXX")"
app="$build/LingoDock.app"
res="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$res/Plugin" "$build/AppIcon.iconset"
cp Info.plist "$app/Contents/"
cp Plugin/{info.json,main.js} "$res/Plugin/"
swift Scripts/Icon.swift "$build/AppIcon.iconset"
iconutil -c icns -o "$res/AppIcon.icns" "$build/AppIcon.iconset"
cp "$build/AppIcon.iconset/icon_128x128@2x.png" "$res/Plugin/icon.png"
for arch in arm64 x86_64; do
    version=13.0
    if [[ "$arch" = x86_64 ]]; then version=14.0; fi
    swiftc -swift-version 5 -parse-as-library -target "$arch-apple-macos$version" \
        -file-prefix-map "$PWD"=. -O Sources/*.swift -o "$build/LingoDock-$arch"
done
xcrun lipo -create "$build/LingoDock-arm64" "$build/LingoDock-x86_64" -output "$app/Contents/MacOS/LingoDock"
xcrun lipo "$app/Contents/MacOS/LingoDock" -verify_arch arm64
xcrun lipo "$app/Contents/MacOS/LingoDock" -verify_arch x86_64
cp LICENSE "$res/LICENSE"
xattr -d com.apple.FinderInfo "$app" 2>/dev/null || true
codesign --force --sign - --identifier org.lingodock.bob.helper "$app"
codesign --verify --strict --verbose=2 "$app"
plutil -lint "$app/Contents/Info.plist"
printf '%s\n' "$app" >.build/latest
printf 'App: %s\n' "$app"
