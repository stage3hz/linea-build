#!/usr/bin/env bash
# Linux host fallback when no macOS runner is available. Voice uses the bars only, no CGPath.
set -euo pipefail
cd "$(dirname "$0")/.."
base=$(mktemp -d)
trap 'rm -rf "$base"' EXIT
swiftc --version
uname -m
python3 SpektrTests/extract.py "$base/Parts.swift"
test -f ../shared/spektr/Invizent.h
test -f ../shared/spektr/Invizent.cpp
python3 SpektrTests/linux.py "$base"
printf '#include "InvizentCore.h"\nint64_t study_peak_rss_bytes(void);\nuint64_t study_thread_ns(void);\n' > "$base/StudyBridge.h"
cc -O2 -c SpektrTests/MemoryLinux.c -o "$base/memory.o"
c++ -O3 -std=c++17 -fwrapv -fexceptions -ffp-contract=off -c Sources/Attachments/SpektrUpscale.cpp -o "$base/kernels.o"
for variant in swift spektr; do
    flags=(-D SPEKTR_BASELINE)
    if [ "$variant" = spektr ]; then
        flags=(-D SPEKTR_PHOTOS -D SPEKTR_REQUIRE_NATIVE -D SPEKTR_DOCUMENT -D SPEKTR_ROUTE -D SPEKTR_QUALITY -D SPEKTR_VOICE)
    fi
    swiftc -O -swift-version 5 -whole-module-optimization \
        "${flags[@]}" -I "$PWD/Sources/Core" -import-objc-header "$base/StudyBridge.h" \
        "$base/Parts.swift" Sources/Attachments/SpektrPhotos.swift Sources/Core/SpektrKernels.swift \
        "$base/main.swift" "$base/kernels.o" "$base/memory.o" -lstdc++ -o "$base/$variant"
done
python3 SpektrTests/compare.py "$base" --linux
