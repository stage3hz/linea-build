// Independent Swift control for the same two-pass filter as the spektr kernel.
// Source and result pixels are straight ARGB. All intermediate sums are signed.
enum SwiftControl {
    private struct Weights {
        let w0: Int
        let w1: Int
        let w2: Int
        let w3: Int

        init(_ w0: Int, _ w1: Int, _ w2: Int, _ w3: Int) {
            self.w0 = w0
            self.w1 = w1
            self.w2 = w2
            self.w3 = w3
        }

        @inline(__always)
        func dot(_ a: Int, _ b: Int, _ c: Int, _ d: Int) -> Int {
            w0 * a + w1 * b + w2 * c + w3 * d
        }
    }

    // Exact Catmull-Rom weights times 1024, sorted by fractional sample phase.
    // 2x uses 1/4 and 3/4. 4x uses 1/8, 3/8, 5/8 and 7/8.
    private static let double = [
        Weights(-72, 888, 232, -24),
        Weights(-24, 232, 888, -72)
    ]
    private static let quadruple = [
        Weights(-49, 987, 93, -7),
        Weights(-75, 745, 399, -45),
        Weights(-45, 399, 745, -75),
        Weights(-7, 93, 987, -49)
    ]

    private struct Column {
        var a = 0
        var r = 0
        var g = 0
        var b = 0

        @inline(__always)
        mutating func add(_ argb: UInt32, _ weight: Int) {
            let weightedAlpha = Int(argb >> 24) * weight
            a += weightedAlpha
            r += Int((argb >> 16) & 255) * weightedAlpha
            g += Int((argb >> 8) & 255) * weightedAlpha
            b += Int(argb & 255) * weightedAlpha
        }
    }

    @inline(__always)
    private static func component(_ value: Int, _ alpha: Int) -> UInt32 {
        // Negative overshoots round and clamp to zero. Positive ties round up.
        if value <= 0 { return 0 }
        return UInt32(min(255, (value + alpha / 2) / alpha))
    }

    @inline(__always)
    private static func pixel(_ p: Column, _ q: Column, _ r: Column, _ s: Column,
                              _ weights: Weights) -> UInt32 {
        // Each pass contributes a factor of 1024. Avoid rounding between passes.
        let alpha = weights.dot(p.a, q.a, r.a, s.a)
        guard alpha > (1 << 19) else { return 0 }
        let a = UInt32(min(255, (alpha + (1 << 19)) >> 20))
        let red = component(weights.dot(p.r, q.r, r.r, s.r), alpha)
        let green = component(weights.dot(p.g, q.g, r.g, s.g), alpha)
        let blue = component(weights.dot(p.b, q.b, r.b, s.b), alpha)
        return (a << 24) | (red << 16) | (green << 8) | blue
    }

    static func upscale(_ image: PixelImage, scale: Int) throws -> PixelImage {
        guard scale == 2 || scale == 4 else { throw PhotoFailure("INVALID_OPTIONS") }
        let w = image.width
        let h = image.height
        guard w > 0, h > 0 else { throw PhotoFailure("INVALID_OPTIONS") }
        guard w <= (8_000_000 / (scale * scale)) / h else {
            throw PhotoFailure("OUTPUT_TOO_LARGE")
        }
        guard image.pixels.count == w * h else { throw PhotoFailure("INVALID_OPTIONS") }
        let width = w * scale
        let height = h * scale
        let weights = scale == 2 ? double : quadruple
        let bits = scale == 2 ? 1 : 2
        let half = scale / 2
        let phaseMask = scale - 1
        var output = [UInt32](repeating: 0, count: width * height)
        var row = [Column](repeating: Column(), count: w + 4)

        for y in 0..<height {
            // The arithmetic right shift implements floor even at the first pixel.
            let sy = (y - half) >> bits
            let wy = weights[(y - half) & phaseMask]
            let i0 = max(0, sy - 1) * w
            let i1 = max(0, sy) * w
            let i2 = min(h - 1, sy + 1) * w
            let i3 = min(h - 1, sy + 2) * w
            for x in 0..<w {
                var column = Column()
                column.add(image.pixels[i0 + x], wy.w0)
                column.add(image.pixels[i1 + x], wy.w1)
                column.add(image.pixels[i2 + x], wy.w2)
                column.add(image.pixels[i3 + x], wy.w3)
                row[x + 2] = column
            }

            // Two repeated samples on each side handle the clamped boundary.
            row[0] = row[2]
            row[1] = row[2]
            row[w + 2] = row[w + 1]
            row[w + 3] = row[w + 1]
            let start = y * width
            for x in 0..<width {
                let left = ((x - half) >> bits) + 1
                let wx = weights[(x - half) & phaseMask]
                output[start + x] = pixel(row[left], row[left + 1], row[left + 2],
                                          row[left + 3], wx)
            }
        }
        return PixelImage(width: width, height: height, pixels: output)
    }
}
