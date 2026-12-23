#!/usr/bin/env bash
# Isolated Android emulator. Requires a single running emulator, SDK, NDK, CMake 3.22.1 and JDK 21.
set -euo pipefail
cd "$(dirname "$0")/.."
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:?missing Android SDK}}"
pkg=com.linea.messenger.preview.spektrbench
testpkg="$pkg.test"
checkpkg() {
  local name
  name=$("$aapt" dump badging "$1" | sed -n "s/^package: name='\([^']*\)'.*/\1/p")
  [[ "$name" == "$2" ]] || { echo "unexpected APK id $name" >&2; exit 1; }
}
aapt="$(find "$sdk/build-tools" -type f -name aapt | sort -V | tail -1)"
[[ -x "$aapt" ]]
adb wait-for-device
[[ "$(adb shell getprop ro.kernel.qemu | tr -d '\r')" == 1 ]] || { echo 'Use a disposable emulator' >&2; exit 1; }
declare -A baseline
for group in kotlin spektr; do
  modules=
  if [[ "$group" == spektr ]]; then modules=photo,luma,wave,route; fi
  ./gradlew --no-daemon :app:assembleDebug :app:assembleDebugAndroidTest -PspektrBench=true "-Pspektr=$modules"
  apk=app/build/outputs/apk/debug/app-debug.apk
  tests=app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk
  checkpkg "$apk" "$pkg"
  checkpkg "$tests" "$testpkg"
  adb install -r -t "$apk"
  adb install -r -t "$tests"
  if [[ "${SPEKTR_SINGLE:-0}" == 1 ]]; then
    for task in photo2 waveDraft document; do
      for trial in 1 2 3 4 5; do
        adb shell am force-stop "$pkg"
        result="$(adb shell am instrument -w -e task "$task" -e single true "$testpkg/com.linea.messenger.spektr.SpektrProbe")"
        echo "$result"
        grep -Fq "ANDROID_SINGLE task=$task " <<< "$result"
        checksum="$(sed -n 's/.*checksum=\([-0-9]*\).*/\1/p' <<< "$result")"
        [[ -n "$checksum" ]]
        if [[ "$group" == kotlin && "$trial" == 1 ]]; then baseline[$task]="$checksum"; fi
        [[ "${baseline[$task]}" == "$checksum" ]]
        if [[ "$group" == spektr ]]; then grep -Fq "candidate=true " <<< "$result"; fi
      done
    done
  fi
  for task in photo2 photo4 document wave waveDraft; do
    adb shell am force-stop "$pkg"
    result="$(adb shell am instrument -w -e task "$task" "$testpkg/com.linea.messenger.spektr.SpektrProbe")"
    echo "$result"
    grep -Fq "ANDROID_DEVICE task=$task " <<< "$result"
    checksum="$(sed -n 's/.*checksum=\([-0-9]*\).*/\1/p' <<< "$result")"
    [[ -n "$checksum" ]]
    if [[ "$group" == kotlin ]]; then baseline[$task]="$checksum"
    else
      [[ "${baseline[$task]}" == "$checksum" ]] || { echo "Mismatched $task" >&2; exit 1; }
      grep -Fq "candidate=true " <<< "$result"
    fi
  done
done
