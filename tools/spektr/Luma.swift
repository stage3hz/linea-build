import Darwin
import Dispatch

// Only the monochrome path can drop the opaque image. Neither the local
// paper estimate nor the subsequent threshold is part of this benchmark.
private enum LumaStudy {
    // From PhotoPixels.swift: whiteBackground and the start of document.
    static func channel(_ p: UInt32, _ shift: UInt32) -> Int { Int((p >> shift) & 255) }
    static func color(_ a: Int, _ r: Int, _ g: Int, _ b: Int) -> UInt32 {
        UInt32(a) << 24 | UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b)
    }
    static func whiteBackground(_ image: PixelImage) -> PixelImage {
        let output = image.pixels.map { pixel -> UInt32 in
            let a = channel(pixel,24)
            func blend(_ shift: UInt32) -> Int { (channel(pixel,shift)*a+255*(255-a)+127)/255 }
            return color(255,blend(16),blend(8),blend(0))
        }
        return PixelImage(width:image.width,height:image.height,pixels:output)
    }
    @inline(never)
    static func original(_ image: PixelImage) -> [UInt8] {
        let opaque = whiteBackground(image)
        return opaque.pixels.map { pixel -> UInt8 in
            let r: Int = channel(pixel,16)*77
            let g: Int = channel(pixel,8)*150
            let b: Int = channel(pixel,0)*29
            return UInt8((r+g+b+128)/256)
        }
    }

    @inline(never)
    static func fused(_ image: PixelImage) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: image.pixels.count)
        // Each blend numerator <= 65152. The luma numerator <= 65408.
        for i in image.pixels.indices {
            let p = image.pixels[i]
            let a = p >> 24
            let white = 255 &* (255 &- a) &+ 127
            let r = (((p >> 16) & 255) &* a &+ white) / 255
            let g = (((p >> 8) & 255) &* a &+ white) / 255
            let b = ((p & 255) &* a &+ white) / 255
            let rg = r &* 77 &+ g &* 150
            let y = rg &+ b &* 29 &+ 128
            output[i] = UInt8(truncatingIfNeeded: y >> 8)
        }
        return output
    }

    @inline(never)
    static func native(_ image: PixelImage) -> [UInt8] {
        let n = image.pixels.count
        var output = [UInt8](repeating: 0, count: n)
        var written: Int64 = -1
        let status = image.pixels.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { target in
                spektr_luma(source.baseAddress, Int64(n), target.baseAddress, Int64(n), &written)
            }
        }
        precondition(status == 0 && written == Int64(n))
        return output
    }
}

func runLumaStudy() {
    let w = 1024, h = 768
    var state: UInt32 = 0x517cc1b7
    var pixels = [UInt32](repeating: 0, count: w*h)
    for i in pixels.indices {
        state = state &* 1664525 &+ 1013904223
        pixels[i] = state
    }
    pixels[0] = 0
    pixels[1] = 0xffffffff
    pixels[2] = 0xff000000
    let image = PixelImage(width:w, height:h, pixels:pixels)
    let expected = LumaStudy.original(image)
    precondition(expected[0] == 255 && expected[1] == 255 && expected[2] == 0)
    let labels = ["original","swift","spektr"]
    let methods: [(PixelImage) -> [UInt8]] = [LumaStudy.original,LumaStudy.fused,LumaStudy.native]
    let orders = [[0,1,2],[2,1,0],[1,2,0],[0,2,1],[2,0,1],[1,0,2]]
    var logs = [String]()
    for method in methods { precondition(method(image) == expected) }
    for round in 0..<12 {
        for index in orders[round % 6] {
            let method = methods[index]
            let t0 = DispatchTime.now().uptimeNanoseconds
            let c0 = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            let result = method(image)
            let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - c0
            let wall = DispatchTime.now().uptimeNanoseconds - t0
            precondition(result == expected && wall > 0 && cpu > 0)
            logs.append("LUMA \(round) \(labels[index]) \(wall) \(cpu)")
        }
    }
    for row in logs { print(row) }
    print("SPEKTR_LUMA_OK width=\(w) height=\(h) checks=\(logs.count) mismatches=0")
}
