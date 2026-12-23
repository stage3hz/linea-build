#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
src=native/ios/Sources/Attachments
testsrc=tools/spektr
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
# The unmodified arithmetic functions use Foundation. The parts that require
# Vision/CoreGraphics are unrelated to the pixel test and omitted on Linux.
{
    echo 'import Foundation'
    sed -n '/^struct PhotoFailure:/,/^enum PhotoBackground {/p' "$src/PhotoPixels.swift" | sed '$d'
} > "$build/PhotoPixels.swift"
swiftc --version
clang++ --version
clang++ -O3 -std=c++17 -fwrapv -fexceptions -ffp-contract=off -c "$src/SpektrUpscale.cpp" -o "$build/photos.o"
swiftc -O -swift-version 5 -D SPEKTR_PHOTOS -D SPEKTR_REQUIRE_NATIVE -import-objc-header "$src/SpektrUpscale.h" \
    "$build/PhotoPixels.swift" "$src/SpektrPhotos.swift" \
    "$testsrc/SwiftControl.swift" "$testsrc/main.swift" \
    "$build/photos.o" -lstdc++ -o "$build/photos"
"$build/photos"
