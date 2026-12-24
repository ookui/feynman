#!/bin/zsh
# Use a private build directory and compile production code once for every suite.
set -eu
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/feynman-checks.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
core="${NOTECORE_DIR:-${PWD:h}/NoteCore}"
if [[ ! -x "$core/build.sh" || ! -f "$core/Editor/NativeReaderView.swift" ]]; then
    print -u2 "Missing NoteCore at $core. Check out NoteCore beside Feynman or set NOTECORE_DIR."
    exit 1
fi
"$core/build.sh" --abi 1 --output "$work"
sdk=$(xcrun --show-sdk-path)
if [[ -d "${sdk:h}/MacOSX26.5.sdk" ]]; then sdk="${sdk:h}/MacOSX26.5.sdk"; fi
target=arm64-apple-macos14.0
flags=(-D FEYNMAN_HOST -I "$core/include" -sdk "$sdk" -target "$target" -swift-version 5 -module-cache-path "${TMPDIR:-/tmp}/feynman-swift-modules")
clang -isysroot "$sdk" -target "$target" -O2 Helpers/FeynmanTTY.c -o "$work/FeynmanTTY"
Helpers/HTMLReport/build.sh "$work/PlugIns" "$sdk" "$target"
ditto Sources "$work/Sources"
ditto Tests "$work/Tests"
ditto "$core/Editor" "$work/Editor"
ditto "$core/Tests" "$work/Tests"
swiftc "${flags[@]}" -D FEYNMAN_TESTS -enable-testing -emit-library -emit-module \
    -module-name FeynmanCore -emit-module-path "$work/FeynmanCore.swiftmodule" \
    -whole-module-optimization "$work"/Editor/*.swift "$work"/Sources/*.swift "$work/libnotecore.a" -o "$work/libFeynmanCore.dylib"
if (( $# )); then suites=("$@")
else suites=(NativeReaderTests StorageTests InlineDraftTests ProjectSearchTests \
    PageLinkTests EntryHierarchyTests CompanyTests ReferenceDeletionTests AtlasTests LiveRelationTests)
    for file in "$work"/Tests/Native*Tests.swift; do suites+=("${file:t:r}"); done
fi
typeset -U suites
failed=()
for suite in "${suites[@]}"; do
    print "== $suite =="
    { print '@testable import FeynmanCore'; cat "$work/Tests/$suite.swift"; } >"$work/$suite.swift"
    args=()
    case "$suite" in
        NativeTableTests) args=(--controls);;
        NativeGraphTests|NativeDiagramTests) args=(--draw);;
    esac
    if ! swiftc "${flags[@]}" -parse-as-library -I "$work" -L "$work" -lFeynmanCore "$work/$suite.swift" -o "$work/$suite" ||
       ! "$work/$suite" "${args[@]}"; then failed+=("$suite"); fi
done
if (( ${#failed} )); then print -u2 "Failed: ${failed[*]}"; exit 1; fi
print "Passed ${#suites} native test suites."
