#!/usr/bin/env bash
# Standalone INVIZENT photo-kernel check. No app, provisioning or credentials.
set -euo pipefail

cd "$(dirname "$0")/../.."
src=native/ios/Sources/Attachments
testsrc=tools/spektr
build=$(mktemp -d "${TMPDIR:-/tmp}/spektr-ios.XXXXXXXX")
udid=
cleanup() {
    if [[ -n "$udid" ]]; then
        xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
        xcrun simctl delete "$udid" >/dev/null 2>&1 || true
    fi
    rm -rf "$build"
}
trap cleanup EXIT

xcodebuild -version
xcrun swiftc --version
arch=$(uname -m)
compile() {
    local sdk=$1 triple=$2 sysroot
    sysroot=$(xcrun --sdk "$sdk" --show-sdk-path)
    echo "[compile] $sdk $triple"
    xcrun --sdk "$sdk" clang++ -isysroot "$sysroot" -target "$triple" \
        -O3 -std=c++17 -fwrapv -fexceptions -ffp-contract=off \
        -c "$src/SpektrUpscale.cpp" -o "$build/$sdk.o"
    xcrun --sdk "$sdk" swiftc -sdk "$sysroot" -target "$triple" \
        -O -swift-version 5 -D SPEKTR_PHOTOS \
        -import-objc-header "$src/SpektrUpscale.h" \
        "$src/PhotoPixels.swift" "$src/SpektrPhotos.swift" \
        "$testsrc/SwiftControl.swift" "$testsrc/main.swift" \
        "$build/$sdk.o" -lc++ -o "$build/$sdk"
    file "$build/$sdk"
    xcrun vtool -show-build "$build/$sdk"
}

# A successful device link does not imply execution on a physical phone.
compile iphoneos arm64-apple-ios17.0
compile iphonesimulator "$arch-apple-ios17.0-simulator"

# Keep the host measurement distinct from the simulator.
compile macosx "$arch-apple-macosx15.0"
echo "[host] macOS $arch"
"$build/macosx" | tee "$build/host.log"
grep -Eq '^SPEKTR_OK([[:space:]]|$)' "$build/host.log"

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
xcrun simctl bootstatus "$udid" -b
xcrun simctl spawn "$udid" "$build/iphonesimulator" | tee "$build/simulator.log"
grep -Eq '^SPEKTR_OK([[:space:]]|$)' "$build/simulator.log"
echo "SPEKTR_SIMULATOR_PASS"
