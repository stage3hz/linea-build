#!/usr/bin/env bash
# Standalone INVIZENT photo-kernel check. No app, provisioning or credentials.
set -euo pipefail

cd "$(dirname "$0")/../.."
src=native/ios/Sources/Attachments
testsrc=tools/spektr
stage=${1:-all}
case "$stage" in
    all) build=$(mktemp -d "${TMPDIR:-/tmp}/spektr-ios.XXXXXXXX") ;;
    device|simulator|package|mac|run) build="${RUNNER_TEMP:?}/spektr-ios"; mkdir -p "$build" ;;
    *) exit 2 ;;
esac
udid=
cleanup() {
    if [[ -n "$udid" ]]; then
        xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
        xcrun simctl delete "$udid" >/dev/null 2>&1 || true
    fi
    if [[ "$stage" = all ]]; then rm -rf "$build"; fi
}
trap cleanup EXIT

xcodebuild -version
xcrun swiftc --version
arch=$(uname -m)
mkdir -p "$build/Headers"
cp "$src/SpektrUpscale.h" "$build/Headers/"
printf '%s\n' 'module SpektrPhotosKit { header "SpektrUpscale.h" link "c++" export * }' > "$build/Headers/module.modulemap"
# Isolate the exact arithmetic, guards and two conversion methods. Vision,
# foreground extraction, stroke editing and inpainting are outside this test.
{
    echo 'import Foundation'
    echo 'import CoreGraphics'
    sed -n '/^struct PhotoFailure:/,/^  private static func byte(/p' "$src/PhotoPixels.swift"
    sed -n '/^  private static func cubic(/,/^enum PhotoBackground {/p' "$src/PhotoPixels.swift" | sed '$d'
    sed -n '/^enum PhotoBitmap {/,$p' "$src/PhotoPixels.swift"
} > "$build/PhotoPixels.swift"
compile() {
    local sdk=$1 triple=$2 sysroot
    sysroot=$(xcrun --sdk "$sdk" --show-sdk-path)
    echo "[compile] $sdk $triple"
    xcrun --sdk "$sdk" clang++ -isysroot "$sysroot" -target "$triple" \
        -O3 -std=c++17 -fwrapv -fexceptions -ffp-contract=off \
        -c "$src/SpektrUpscale.cpp" -o "$build/$sdk.o"
    xcrun libtool -static -o "$build/libSpektrPhotosKit-$sdk.a" "$build/$sdk.o"
    # Keep diagnostic kernels outside the app target and photo XCFramework.
    xcrun --sdk "$sdk" clang++ -isysroot "$sysroot" -target "$triple" \
        -O3 -std=c++17 -fwrapv -fexceptions -ffp-contract=off \
        -c "$testsrc/Candidates.cpp" -o "$build/extra-$sdk.o"
    cat "$src/SpektrUpscale.h" "$testsrc/Candidates.h" > "$build/Study.h"
    xcrun --sdk "$sdk" swiftc -sdk "$sysroot" -target "$triple" \
        -O -swift-version 5 -D SPEKTR_PHOTOS -D SPEKTR_REQUIRE_NATIVE \
        -import-objc-header "$build/Study.h" \
        "$build/PhotoPixels.swift" "$src/SpektrPhotos.swift" \
        "$testsrc/WaveStudy.swift" "$testsrc/Luma.swift" "$build/extra-$sdk.o" \
        "$testsrc/SwiftControl.swift" "$testsrc/main.swift" \
        "$build/libSpektrPhotosKit-$sdk.a" -lc++ -o "$build/$sdk"
    file "$build/$sdk"
    xcrun vtool -show-build "$build/$sdk"
    # Static instruction mix only. Counts are not execution frequencies or cycles.
    xcrun otool -tvV "$build/$sdk" > "$build/$sdk.s"
    python3 - "$sdk" "$build/$sdk.s" <<'PYASM'
import collections, re, sys
symbols = collections.defaultdict(list)
name = ''
with open(sys.argv[2]) as stream:
    for line in stream:
        if line.startswith('_') and line.strip().endswith(':'):
            name = line.strip()[:-1]
        m = re.match(r'^[0-9a-f]{12,16}\s+(?:[0-9a-f]{8}\s+)?([a-z][.a-z0-9]*)\b', line)
        if m and name:
            symbols[name].append(m[1])
for label in ['spektr','swift']:
    candidates = []
    for key,ops in symbols.items():
        native = 'spektr_' in key or 'sk_v' in key
        swift = ('SwiftControl' in key and 'upscale' in key) or 'makeBars' in key or 'LumaStudy' in key
        if (native if label == 'spektr' else swift):
            candidates.append((len(ops),key,ops))
    for n,key,ops in sorted(candidates,reverse=True)[:8]:
        print('SPEKTR_ASM',sys.argv[1],label,key[:110],n,','.join(f'{k}={v}' for k,v in sorted(collections.Counter(ops).items())))
PYASM
}

# A successful device link does not imply execution on a physical phone.
if [[ "$stage" = device || "$stage" = all ]]; then
    compile iphoneos arm64-apple-ios17.0
fi
if [[ "$stage" = simulator || "$stage" = all ]]; then
    compile iphonesimulator "$arch-apple-ios17.0-simulator"
fi
if [[ "$stage" = package || "$stage" = all ]]; then

# Verify the other simulator slice and the Xcode packager, without uploading artifacts.
other=arm64
if [[ "$arch" = arm64 ]]; then other=x86_64; fi
xcrun --sdk iphonesimulator clang++ -isysroot "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
    -target "$other-apple-ios17.0-simulator" -std=c++17 -fwrapv -fexceptions -O3 -ffp-contract=off \
    -c "$src/SpektrUpscale.cpp" -o "$build/other.o"
xcrun libtool -static -o "$build/other.a" "$build/other.o"
mkdir -p "$build/device" "$build/sim"
cp "$build/libSpektrPhotosKit-iphoneos.a" "$build/device/libSpektrPhotosKit.a"
xcrun lipo -create "$build/libSpektrPhotosKit-iphonesimulator.a" "$build/other.a" \
    -output "$build/sim/libSpektrPhotosKit.a"
xcodebuild -create-xcframework \
    -library "$build/device/libSpektrPhotosKit.a" -headers "$build/Headers" \
    -library "$build/sim/libSpektrPhotosKit.a" -headers "$build/Headers" \
    -output "$build/SpektrPhotosKit.xcframework"
plutil -p "$build/SpektrPhotosKit.xcframework/Info.plist"
echo "SPEKTR_XCFRAMEWORK_PASS"
fi

if [[ "$stage" = mac || "$stage" = all ]]; then

# Keep the host measurement distinct from the simulator.
compile macosx "$arch-apple-macosx15.0"
echo "[host] macOS $arch"
"$build/macosx" | tee "$build/host.log"
grep -Eq '^SPEKTR_OK([[:space:]]|$)' "$build/host.log"

fi
if [[ "$stage" != all && "$stage" != run ]]; then exit 0; fi
# Reuse an installed runtime, but create and delete only our own device.
xcrun simctl list -j > "$build/devices.json"
python3 - "$build/devices.json" > "$build/pair" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    data = json.load(f)
choices = []
for r in data["runtimes"]:
    rt = r["identifier"]
    if not r.get("isAvailable") or ".SimRuntime.iOS-" not in rt:
        continue
    version = tuple(int(x) for x in r["version"].split("."))
    if version < (17,):
        continue
    types = [d.get("deviceTypeIdentifier", "") for d in data["devices"].get(rt, [])
             if d.get("isAvailable")]
    types.extend(d["identifier"] for d in r.get("supportedDeviceTypes", []))
    for model in types:
        if ".SimDeviceType.iPhone-" in model:
            choices.append((version, rt, model))
            break
if not choices:
    sys.exit("Install an iOS 17+ iPhone Simulator runtime in Xcode.")
_, runtime, device = max(choices)
print(runtime, device)
PY
read -r runtime model < "$build/pair"
echo "[simulator] $runtime $model $arch"
udid=$(xcrun simctl create "Spektr-$$" "$model" "$runtime")
python3 - "$udid" <<'PYBOOT'
import sys, subprocess
subprocess.run(["xcrun","simctl","bootstatus",sys.argv[1],"-b"],timeout=300,check=True)
PYBOOT
xcrun simctl spawn "$udid" "$build/iphonesimulator" | tee "$build/simulator.log"
grep -Eq '^SPEKTR_OK([[:space:]]|$)' "$build/simulator.log"
grep -Eq '^SPEKTR_BITMAP_OK([[:space:]]|$)' "$build/simulator.log"
echo "SPEKTR_SIMULATOR_PASS"
