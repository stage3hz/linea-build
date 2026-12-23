#!/usr/bin/env bash
# Standalone macOS or booted iOS simulator fixtures. No phone, signing, app launch, network or credentials.
set -euo pipefail
cd "$(dirname "$0")/.."
base=$(mktemp -d "${TMPDIR:-/tmp}/spektr-comparison.XXXXXXXX")
trap 'rm -rf "$base"' EXIT
sdk=macosx
triple="$(uname -m)-apple-macosx15.0"
if [ "$#" -gt 0 ]; then
    test "$#" -eq 1
    test -n "$1"
    sdk=iphonesimulator
    triple="$(uname -m)-apple-ios17.0-simulator"
fi
sysroot=$(xcrun --sdk "$sdk" --show-sdk-path)
xcrun swiftc --version
echo "SPEKTR_IOS_TARGET $triple"
python3 SpektrTests/extract.py "$base/Parts.swift"
test -f ../shared/spektr/Invizent.h
test -f ../shared/spektr/Invizent.cpp
printf '#include "InvizentCore.h"\nint64_t study_peak_rss_bytes(void);\nint64_t study_footprint_bytes(void);\n' > "$base/StudyBridge.h"
xcrun --sdk "$sdk" clang -target "$triple" -isysroot "$sysroot" -O2 -c SpektrTests/Memory.c -o "$base/memory.o"
xcrun --sdk "$sdk" clang++ -target "$triple" -isysroot "$sysroot" -O3 -std=c++17 -fwrapv -fexceptions -ffp-contract=off \
    -c Sources/Attachments/SpektrUpscale.cpp -o "$base/kernels.o"
for variant in swift spektr; do
    flags=(-D SPEKTR_BASELINE)
    if [ "$variant" = spektr ]; then
        flags=(-D SPEKTR_PHOTOS -D SPEKTR_REQUIRE_NATIVE -D SPEKTR_DOCUMENT -D SPEKTR_ROUTE -D SPEKTR_QUALITY -D SPEKTR_VOICE)
    fi
    xcrun --sdk "$sdk" swiftc -target "$triple" -sdk "$sysroot" -O -swift-version 5 -whole-module-optimization \
        "${flags[@]}" -I "$PWD/Sources/Core" -import-objc-header "$base/StudyBridge.h" \
        "$base/Parts.swift" Sources/Attachments/SpektrPhotos.swift Sources/Core/SpektrKernels.swift \
        SpektrTests/main.swift "$base/kernels.o" "$base/memory.o" -lc++ -Xlinker -dead_strip -o "$base/$variant"
done
python3 SpektrTests/compare.py "$base" "$@"
