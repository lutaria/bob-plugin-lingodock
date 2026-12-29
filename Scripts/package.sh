#!/bin/bash
# Build one DMG. Keep the personalized import file out of the release.
set -euo pipefail
cd "$(dirname "$0")/.."
export LC_ALL=C
root="$PWD"
version="$(plutil -extract CFBundleShortVersionString raw Info.plist)"
test "$version" = "$(plutil -extract version raw Plugin/info.json)"
out="${1:-$root/dist}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
name="LingoDock-$version-beta.1-macOS-universal.dmg"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/LingoDock.dmg.XXXXXXXX")"
stage="$scratch/image"
mount="$scratch/volume"
mounted=0
cleanup() {
    if [[ "$mounted" = 1 ]]; then
        hdiutil detach "$mount" -quiet || return 1
    fi
    rm -rf "$scratch"
}
trap cleanup EXIT
mkdir "$stage" "$mount"
bash Scripts/build.sh
app="$(cat .build/latest)"
ditto --norsrc --noextattr "$app" "$stage/LingoDock.app"
ln -s /Applications "$stage/Applications"
cp Docs/Install.txt "$stage/Install.txt"
bash Scripts/audit.sh "$stage"
hdiutil create -quiet -srcfolder "$stage" -volname LingoDock -fs HFS+ -format UDZO "$scratch/$name"
hdiutil verify -quiet "$scratch/$name"
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$mount" "$scratch/$name"
mounted=1
codesign --verify --strict --verbose=2 "$mount/LingoDock.app"
test "$(readlink "$mount/Applications")" = /Applications
res="$mount/LingoDock.app/Contents/Resources"
cmp "$res/Plugin/main.js" Plugin/main.js
cmp "$res/Plugin/info.json" Plugin/info.json
cmp "$res/LICENSE" LICENSE
test "$(find "$res/Plugin" -type f | wc -l | tr -d ' ')" = 3
xcrun lipo "$mount/LingoDock.app/Contents/MacOS/LingoDock" -verify_arch arm64
xcrun lipo "$mount/LingoDock.app/Contents/MacOS/LingoDock" -verify_arch x86_64
bash Scripts/audit.sh "$mount"
hdiutil detach -quiet "$mount"
mounted=0
cp "$scratch/$name" "$out/$name"
(cd "$out" && shasum -a 256 "$name" > "$name.sha256" && shasum -a 256 -c "$name.sha256")
