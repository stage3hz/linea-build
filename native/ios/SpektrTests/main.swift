import Foundation
import CoreGraphics
import Darwin
import Dispatch

// Only synthetic inputs. Verification and timing run in separate processes.
func pixels(_ width: Int, _ height: Int, _ seed: UInt32) -> PixelImage {
    var state = seed
    var buffer = [UInt32](repeating: 0, count: width * height)
    for i in buffer.indices {
        state = state &* 1664525 &+ 1013904223
        buffer[i] = state
    }
    buffer[0] = 0
    if buffer.count > 1 { buffer[1] = 0xffff_ffff }
    if buffer.count > 2 { buffer[2] = 0xff00_0000 }
    return PixelImage(width: width, height: height, pixels: buffer)
}

func samples(_ count: Int) -> [Double] {
    var seed: UInt32 = 55
    return (0..<count).map { _ in
        seed = seed &* 1664525 &+ 1013904223
        return Double(seed) / Double(UInt32.max)
    }
}

typealias Route = [(String, ServerPool.Rtt)]
func route(_ n: Int) -> Route {
    let a: ServerPool.Rtt = n % 8 == 3 ? .dead : .ms(200)
    let b = Double(137 + n % 8)
    return [("a", a), ("b", .ms(b)), ("c", .ms(210))]
}

func verify() throws {
    // Emit deterministic bytes for the host to compare outside the timer.
    var values = [UInt64]()
    for (w, h) in [(1, 1), (2, 5), (127, 3), (128, 7), (129, 5), (257, 4)] {
        let image = pixels(w, h, 72)
        for factor in [2, 4] {
            let up = try PhotoPixels.upscale(image, scale: factor)
            precondition(up.width == w * factor && up.height == h * factor)
            values.append(contentsOf: up.pixels.map { UInt64($0) })
        }
        for bw in [true, false] {
            let result = PhotoPixels.document(image, monochrome: bw)
            values.append(contentsOf: result.pixels.map { UInt64($0) })
        }
    }
    for n in [0, 1, 2, 55, 104, 600, 6000, 20000] {
        let path = VoicePreviewPanel.wavePath(samples: samples(n), size: CGSize(width: 312, height: 13))
        path.applyWithBlock { item in
            let element = item.pointee
            values.append(UInt64(element.type.rawValue))
            let points: Int
            switch element.type {
            case .moveToPoint, .addLineToPoint: points = 1
            case .addQuadCurveToPoint: points = 2
            case .addCurveToPoint: points = 3
            case .closeSubpath: points = 0
            @unknown default: fatalError("Unknown path element")
            }
            for index in 0..<points {
                let p = element.points[index]
                values.append(Double(p.x).bitPattern)
                values.append(Double(p.y).bitPattern)
            }
        }
    }
    let times: [Double?] = [nil, 0, 350, 350.01, 900, 900.01, 1500]
    let speeds: [Double?] = [nil, 0, 199.99, 200, 1999.99, 2000, 4000]
    for ms in times {
        for speed in speeds {
            let tier = NetQuality.classify(rtt: ms, kbps: speed)
            values.append(tier == "slow" ? 0 : (tier == "medium" ? 1 : 2))
        }
    }
    let choices: [String?] = [nil, "a", "b", "c", "missing"]
    let metrics: [ServerPool.Rtt] = [.dead, .ms(0), .ms(40), .ms(60), .ms(61), .ms(100), .ms(139), .ms(140), .ms(141), .ms(200)]
    for a in metrics {
        for b in metrics {
            for c in metrics where !(a == .dead && b == .dead && c == .dead) {
                for current in choices {
                    let pick = ServerPool.choose(current, [("a", a), ("b", b), ("c", c)])
                    values.append(UInt64(choices.firstIndex(of: pick)!))
                }
            }
        }
    }
    #if SPEKTR_ROUTE
    precondition(SpektrRoute.choose(nil, []) == nil)
    precondition(SpektrRoute.choose("a", [("a", .dead)]) == nil)
    precondition(SpektrRoute.choose(nil, [("b", .ms(.nan))]) == nil)
    precondition(SpektrRoute.choose(nil, Array(repeating: ("b", .ms(10)), count: 65)) == nil)
    #endif
    #if SPEKTR_QUALITY
    precondition(SpektrQuality.classify(rtt: -1, kbps: 20) == nil)
    #endif
    #if SPEKTR_VOICE
    precondition(SpektrVoice.waveBars([], count: 0) == nil)
    #endif
    #if SPEKTR_DOCUMENT
    precondition(SpektrScan.luminance(PixelImage(width: 2, height: 2, pixels: [1])) == nil)
    #endif
    values.withUnsafeBufferPointer { buffer in
        let data = Data(bytes: buffer.baseAddress!, count: buffer.count * MemoryLayout<UInt64>.stride)
        FileHandle.standardOutput.write(data)
    }
}

@inline(never)
func once(_ operation: (Int) -> UInt64, _ repetitions: Int) -> UInt64 {
    var checksum: UInt64 = 0
    for i in 0..<repetitions { checksum &+= operation(i) }
    return checksum
}

func measure(_ repetitions: Int, _ operation: (Int) -> UInt64) {
    let warmup = once(operation, repetitions)
    let clock = DispatchTime.now().uptimeNanoseconds
    let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    let check = once(operation, repetitions)
    let elapsedCPU = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu
    let elapsed = DispatchTime.now().uptimeNanoseconds - clock
    let rss = study_peak_rss_bytes()
    let footprint = study_footprint_bytes()
    precondition(warmup == check && rss > 0)
    print("MEASURE \(repetitions) \(elapsed) \(elapsedCPU) \(rss) \(footprint) \(check)")
}

let selected = CommandLine.arguments[1]
switch selected {
case "verify":
    try verify()
case "upscale_x2":
    let image = pixels(640, 480, 128)
    measure(1) { _ in
        let result = try! PhotoPixels.upscale(image, scale: 2)
        return UInt64(result.pixels[128 * result.width + 98])
    }
case "scan_bw":
    let image = pixels(1024, 768, 129)
    measure(1) { _ in
        let result = PhotoPixels.document(image, monochrome: true)
        return UInt64(result.pixels[48 * result.width + 89])
    }
case "voice_600", "voice_20000":
    let input = samples(selected == "voice_600" ? 600 : 20000)
    measure(64) { _ in
        let path = VoicePreviewPanel.wavePath(samples: input, size: CGSize(width: 312, height: 13))
        return UInt64(path.isEmpty ? 0 : 1)
    }
case "route":
    let routes = (0..<8).map { route($0) }
    measure(40000) { index in
        let pick = ServerPool.choose("a", routes[index % 8])
        return pick == "a" ? 1 : 2
    }
case "quality":
    let values: [Double?] = [nil, 180, 400, 1800, 2000, 2200]
    measure(100000) { index in
        let tier = NetQuality.classify(rtt: values[index % 6], kbps: values[(index / 6) % 6])
        return tier == "slow" ? 1 : (tier == "medium" ? 2 : 3)
    }
default:
    fatalError("Unknown test case")
}
