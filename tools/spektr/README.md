# INVIZENT • experimental photo upscaler

This experiment isolates the existing PhotoPixels.upscale call in the iOS attachment editor. The original implementation is retained as PhotoPixels.upscaleSwift. The app keeps using Swift by default. To try the alternate path in a local build, add SPEKTR_PHOTOS to the Invizent target’s Swift Active Compilation Conditions, regenerate the project with XcodeGen, and use C++17 with exceptions enabled for the generated source. Preserve existing build flags and add -fwrapv to C++ compilation. The existing bridging header imports SpektrUpscale.h. No server, credentials, personal photos or app publication are involved in this check.

## Run

- On a Mac with Xcode and an installed iOS 17+ simulator runtime, run `bash tools/spektr/xcode.sh`. This links the photo module for arm64 devices and runs the harness on the Mac and an iOS simulator. It does not install an application on a phone.
- On Linux with Swift and clang++, run `bash tools/spektr/linux.sh`. The harness uses the actual arithmetic from PhotoPixels.swift, excluding classes that need Apple frameworks.
- With spektr 0.2.0, regenerate the native sources using `spektr emit-ios tools/spektr/Upscale.spektr -o native/ios/Sources/Attachments/SpektrUpscale.cpp` and `spektr header tools/spektr/Upscale.spektr -o native/ios/Sources/Attachments/SpektrUpscale.h`. The checked-in C++ file is the generated translation unit, ready for Xcode.

## What is timed

The original Swift implementation uses 16 bicubic samples per output pixel. The Swift control and spektr implementation both use vertical and horizontal passes with Catmull-Rom weights scaled by 1024. The control stores a temporary row. The spektr kernel works in tiles of up to 128 source columns and two neighbours per side. These are implementation comparisons, not pure language speed comparisons.

There are 156 correctness fixtures plus three timed workloads. Inputs are deterministic synthetic straight ARGB pixels, including transparent edges. A warm-up, then twelve runs per implementation per workload cover all six execution orders twice. The median is the mean of the sixth and seventh sorted durations. The timer includes allocation of the result and the Swift bridge. Data generation, verification, image decoding, encoding, UI and networking are outside the timer. Results must match the original Swift pixels exactly, and a failed native call is fatal in the benchmark. In the actual editor such a failure falls back to the original code.

On Apple platforms a second set of 72 timed calls includes the bitmap conversion used in PhotoEditor.swift with only the scale effect enabled. The input and result are CGImage instances. This test times conversion to straight ARGB pixels, scaling and reconstruction of the output CGImage, excluding any file decoding, file compression, UI, transfer or network operations. It uses the editor entry point with the feature enabled, and verifies the native path can handle each bitmap before the timed runs.

The harness defines SPEKTR_REQUIRE_NATIVE in addition to SPEKTR_PHOTOS so that an unexpected fallback in the editor entry point fails the benchmark. Leave SPEKTR_REQUIRE_NATIVE undefined in normal builds to retain the Swift fallback. Five invalid size or buffer fixtures check the outer Swift entry point before allocation.

For the focused Apple check xcode.sh extracts the original image types, arithmetic, input guards and PhotoBitmap methods verbatim from PhotoPixels.swift. This excludes the separate Vision foreground extraction and unrelated editing modes from the test executable. The regular app still uses the complete file.
