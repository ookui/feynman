#!/bin/zsh
set -eu
cd "${0:A:h}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
app="$work/Feynman.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
core="${NOTECORE_DIR:-${PWD:h}/NoteCore}"
if [[ ! -x "$core/build.sh" || ! -f "$core/Editor/NativeReaderView.swift" ]]; then
    print -u2 "Missing NoteCore at $core. Check out NoteCore beside Feynman or set NOTECORE_DIR."
    exit 1
fi
"$core/build.sh" --abi 1 --output "$work"
sdk=$(xcrun --show-sdk-path)
older_sdk="${sdk:h}/MacOSX26.5.sdk"
if [[ -d "$older_sdk" ]]; then sdk="$older_sdk"; fi
target=arm64-apple-macos14.0
clang -isysroot "$sdk" -target "$target" -O2 Helpers/FeynmanTTY.c -o "$app/Contents/MacOS/FeynmanTTY"
swiftc -sdk "$sdk" -swift-version 5 -O -whole-module-optimization -target "$target" -module-cache-path "${TMPDIR:-/tmp}/feynman-swift-modules" -D FEYNMAN_HOST -I "$core/include" "$core"/Editor/*.swift Sources/*.swift "$work/libnotecore.a" -Xlinker -dead_strip -o "$app/Contents/MacOS/Feynman"
codesign --force --sign - "$app/Contents/MacOS/FeynmanTTY"
Helpers/HTMLReport/build.sh "$app/Contents/PlugIns" "$sdk" "$target"
cp Info.plist "$app/Contents/"
for resource in Resources/{Feynman.icns,RelationIcons,*.lproj,*-schema.json}; do
    ditto "$resource" "$app/Contents/Resources/${resource:t}"
done
if otool -L "$app/Contents/MacOS/Feynman" | grep -Eq '/(WebKit|JavaScriptCore)\.framework/'; then
    print -u2 "Unexpected browser dependency in Feynman"
    exit 1
fi
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
mkdir -p build
ditto -c -k --sequesterRsrc --keepParent "$app" "$work/Feynman-macOS.zip"
# Replace the entire bundle. Merging would retain obsolete resources.
if [[ -e build/Feynman.app ]]; then mv build/Feynman.app "$work/previous.app"; fi
if ! mv "$app" build/Feynman.app; then
    if [[ -e "$work/previous.app" ]]; then mv "$work/previous.app" build/Feynman.app; fi
    exit 1
fi
touch build/Feynman.app
mv -f "$work/Feynman-macOS.zip" build/Feynman-macOS.zip
