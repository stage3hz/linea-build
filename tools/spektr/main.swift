import Foundation
import Dispatch

// Reproducible, generated pixels. No user photos, sockets, accounts or credentials.
private var rng: UInt64 = 0x5EED
private func image(_ w: Int, _ h: Int, _ kind: Int) -> PixelImage {
    var pixels = [UInt32]()
    pixels.reserveCapacity(w*h)
    for i in 0..<(w*h) {
        rng = rng &* 6364136223846793005 &+ 1442695040888963407
        var p = UInt32(truncatingIfNeeded: rng >> 32)
        switch kind {
        case 0: p |= 0xff000000
        case 1: p &= 0x00ffffff
        case 2: p &= 0x07ffffff
        case 3: p = (i/w+i%w)%2 == 0 ? 0xff000000 : 0xffffffff
        default: break
        }
        pixels.append(p)
    }
    return PixelImage(width:w, height:h, pixels:pixels)
}

private func equal(_ expected: PixelImage, _ result: PixelImage) {
    precondition(expected.width == result.width && expected.height == result.height)
    precondition(expected.pixels.count == result.pixels.count)
    if expected.pixels != result.pixels {
        for i in expected.pixels.indices where expected.pixels[i] != result.pixels[i] {
            fatalError("pixel \(i), expected \(expected.pixels[i]), got \(result.pixels[i])")
        }
    }
}

private var checks = 0
private var checkedPixels = 0
private func verify(_ input: PixelImage, _ factor: Int) throws {
    let baseline = try PhotoPixels.upscaleSwift(input, scale:factor)
    let swift = try SwiftControl.upscale(input, scale:factor)
    guard let native = SpektrPhotos.upscale(input, scale:factor) else { fatalError("bridge rejected valid input") }
    equal(baseline,swift)
    equal(baseline,native)
    equal(baseline,try PhotoPixels.upscale(input, scale:factor))
    checks += 1
    checkedPixels += baseline.pixels.count
}

private func exercise() throws {
    for s in [2,4] {
        for (w,h) in [(1,1),(1,23),(17,1),(2,2),(4,7),(15,19),(31,17),(127,11),
                      (128,13),(129,7),(255,3),(256,9),(257,5),(331,14),(640,3)] {
            for mode in 0...4 { try verify(image(w,h,mode),s) }
        }
    }
    for (s,values) in [(2,[0,0,5,27]),(4,[6,0,11,31]),(4,[11,2,3,30])] {
        for alpha in [false,true] {
            let pixels = values.map { alpha ? UInt32($0)<<24 : (0xff000000 | UInt32($0)) }
            try verify(PixelImage(width:4,height:1,pixels:pixels),s)
        }
    }
    let one = image(1,1,0)
    precondition(SpektrPhotos.upscale(one, scale:3) == nil)
    precondition(SpektrPhotos.upscale(PixelImage(width:2,height:1,pixels:[]), scale:2) == nil)
    precondition(SpektrPhotos.upscale(PixelImage(width:Int.max,height:2,pixels:[]),scale:4) == nil)
    do {
        _ = try PhotoPixels.upscale(one, scale:3)
        fatalError("wrong scale accepted")
    } catch let err as PhotoFailure { precondition(err.reason == "INVALID_OPTIONS") }
    let bad: [(PixelImage,String)] = [
        (PixelImage(width:2,height:1,pixels:[]), "INVALID_OPTIONS"),
        (PixelImage(width:Int.max,height:2,pixels:[]), "OUTPUT_TOO_LARGE"),
        (PixelImage(width:0,height:1,pixels:[]), "INVALID_OPTIONS"),
        (PixelImage(width:1,height:-1,pixels:[]), "INVALID_OPTIONS"),
        (PixelImage(width:2001,height:1000,pixels:[]), "OUTPUT_TOO_LARGE")
    ]
    for (input, message) in bad {
        do {
            _ = try PhotoPixels.upscale(input,scale:2)
            fatalError("malformed input accepted")
        } catch let err as PhotoFailure { precondition(err.reason == message) }
    }
    print("SPEKTR_INVALID inputs=5 rejected=5")
    let code = spektr_upscale(nil,1,nil,1,1,1,2,nil)
    precondition(code == -1)
}

@inline(never)
private func run(_ index: Int, _ input: PixelImage, _ scale: Int) throws -> PixelImage {
    if index == 0 { return try PhotoPixels.upscaleSwift(input,scale:scale) }
    if index == 1 { return try SwiftControl.upscale(input,scale:scale) }
    // Never hide a fallback in a timed spektr run.
    guard let result = SpektrPhotos.upscale(input,scale:scale) else { fatalError("native call failed") }
    return result
}
private func benchmark(_ w: Int, _ h: Int, _ factor: Int, _ mode: Int) throws {
    let input = image(w,h,mode)
    let expected = try run(0,input,factor)
    equal(expected, try run(1,input,factor))
    equal(expected, try run(2,input,factor))
    equal(expected, try PhotoPixels.upscale(input,scale:factor))
    // All six permutations twice. Only the implementation call, including
    // output allocation, is timed. All timed results are validated afterwards.
    let orders = [[0,1,2],[2,1,0],[1,2,0],[0,2,1],[2,0,1],[1,0,2]]
    var samples = [[UInt64]](repeating: [],count:3)
    for round in 0..<12 {
        for index in orders[round % orders.count] {
            let start = DispatchTime.now().uptimeNanoseconds
            let result = try run(index,input,factor)
            let ns = DispatchTime.now().uptimeNanoseconds - start
            equal(expected,result)
            samples[index].append(ns)
        }
    }
    for index in 0..<3 {
        let label = ["swift_original","swift_optimized","spektr"][index]
        let t = samples[index].sorted()
        let med = Double(t[5] + t[6])/2_000_000
        print("SPEKTR_SAMPLE \(w)x\(h) x\(factor) mode=\(mode) \(label) median_ms=\(med) ns=\(samples[index].map(String.init).joined(separator:","))")
    }
}
try exercise()
print("SPEKTR_PARITY cases=\(checks) pixels=\(checkedPixels) mismatches=0")
try benchmark(256,160,2,4)
try benchmark(640,480,2,0)
try benchmark(320,240,4,0)
#if canImport(CoreGraphics)
import CoreGraphics

// PhotoEditor.swift:639–643 with a decoded CGImage and only the scale effect.
// Include both bitmap conversions and the actual editor entry point.
@inline(never)
private func converted(_ which: Int, _ source: CGImage, _ factor: Int) throws -> CGImage {
    let pixels = try PhotoBitmap.pixels(source)
    let up: PixelImage
    switch which {
    case 0: up = try PhotoPixels.upscaleSwift(pixels,scale:factor)
    case 1: up = try SwiftControl.upscale(pixels,scale:factor)
    default: up = try PhotoPixels.upscale(pixels,scale:factor)
    }
    return try PhotoBitmap.image(up)
}

private func bitmapTest(_ w: Int, _ h: Int, _ factor: Int) throws -> CGImage {
    let source = try PhotoBitmap.image(image(w,h,0))
    let sourcePixels = try PhotoBitmap.pixels(source)
    guard let native = SpektrPhotos.upscale(sourcePixels,scale:factor) else {
        fatalError("bridge rejected bitmap")
    }
    equal(try PhotoPixels.upscaleSwift(sourcePixels,scale:factor),native)
    let expected = try PhotoBitmap.pixels(converted(0,source,factor))
    for variant in [1,2] {
        equal(expected,try PhotoBitmap.pixels(converted(variant,source,factor)))
    }
    let orders = [[0,1,2],[2,1,0],[1,2,0],[0,2,1],[2,0,1],[1,0,2]]
    var samples = [[UInt64]](repeating: [],count:3)
    for round in 0..<12 {
        for index in orders[round % 6] {
            try autoreleasepool {
                let start = DispatchTime.now().uptimeNanoseconds
                let result = try converted(index,source,factor)
                let ns = DispatchTime.now().uptimeNanoseconds - start
                equal(expected,try PhotoBitmap.pixels(result))
                samples[index].append(ns)
            }
        }
    }
    for index in 0..<3 {
        let label = ["swift_original","swift_optimized","spektr"][index]
        let t = samples[index].sorted()
        let med = Double(t[5] + t[6])/2_000_000
        print("SPEKTR_BITMAP \(w)x\(h) x\(factor) mode=0 \(label) median_ms=\(med) ns=\(samples[index].map(String.init).joined(separator:","))")
    }
    return source
}
import Darwin

// Same input and strict native path as the three-way benchmark. Observe each
// stage within a single call. Do not subtract medians of separate experiments.
private struct Stamp {
    let wall = DispatchTime.now().uptimeNanoseconds
    let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
}

@inline(never)
private func profileOne(_ source: CGImage, _ factor: Int, _ native: Bool,
                        _ expected: PixelImage) throws -> [UInt64] {
    let a = Stamp()
    let pixels = try PhotoBitmap.pixels(source)
    let b = Stamp()
    let output: PixelImage
    if native {
        output = try PhotoPixels.upscale(pixels, scale:factor)
    } else {
        output = try SwiftControl.upscale(pixels, scale:factor)
    }
    let c = Stamp()
    let result = try PhotoBitmap.image(output)
    let d = Stamp()
    equal(expected, try PhotoBitmap.pixels(result))
    precondition(d.cpu > a.cpu, "thread clock did not advance")
    return [b.wall-a.wall,c.wall-b.wall,d.wall-c.wall,
            b.cpu-a.cpu,c.cpu-b.cpu,d.cpu-c.cpu]
}

private func stageStudy(_ doubleInput: CGImage, _ quadInput: CGImage) throws {
    let sources = [doubleInput,quadInput]
    let references = try [PhotoBitmap.pixels(converted(0,doubleInput,2)),
                          PhotoBitmap.pixels(converted(0,quadInput,4))]
    // Each group of four rounds balances both the order of the input sizes
    // and the order of implementations. An A/A pair uses Swift on both sides.
    var logs = [String]()
    for r in -4..<24 {
        for idx in (r % 2 == 0 ? [0,1] : [1,0]) {
            let factor = idx == 0 ? 2 : 4
            let reversedOrder = (r + 4) % 4 >= 2
            let labels = reversedOrder ? ["spektr","swift"] : ["swift","spektr"]
            for name in labels {
                let t = try autoreleasepool {
                    try profileOne(sources[idx],factor,name == "spektr",references[idx])
                }
                if r >= 0 {
                    logs.append("STAGES \(factor) \(r) \(name) " + t.map(String.init).joined(separator:" "))
                }
            }
        }
        if r >= 0 && r % 2 == 0 {
            for name in ["first","second"] {
                let t = try autoreleasepool { try profileOne(doubleInput,2,false,references[0]) }
                logs.append("CONTROL 2 \(r) \(name) " + t.map(String.init).joined(separator:" "))
            }
        }
    }
    print("SPEKTR_TIMERS scale round label wallIn wallResize wallOut cpuIn cpuResize cpuOut (ns)")
    for row in logs { print(row) }
    print("SPEKTR_STAGES_OK comparisons=48 controls=12 measured=120")
}

private let source2 = try bitmapTest(640,480,2)
private let source4 = try bitmapTest(320,240,4)
print("SPEKTR_BITMAP_OK workloads=2 timed_runs=72")
try stageStudy(source2,source4)
runWaveStudy()
runLumaStudy()
#endif

print("SPEKTR_OK cases=\(checks) pixels=\(checkedPixels) workloads=3 timed_runs=108")
