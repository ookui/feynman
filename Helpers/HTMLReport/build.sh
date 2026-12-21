#!/bin/zsh
set -eu
cd "${0:A:h}"
bundle="$1/HTMLReport.bundle"
mkdir -p "$bundle/Contents/MacOS"
cp Info.plist "$bundle/Contents/"
swiftc -sdk "$2" -target "$3" -swift-version 5 -module-cache-path "${TMPDIR:-/tmp}/feynman-swift-modules" \
    -O -parse-as-library -emit-library -module-name HTMLReport -Xlinker -install_name -Xlinker @rpath/HTMLReport \
    HTMLReport.swift -o "$bundle/Contents/MacOS/HTMLReport"
codesign --force --sign - "$bundle"
