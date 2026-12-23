// Synchronous, pure computations. Swift owns the inputs and results, including the route allowlist.
// Every optional result means "fall back to the existing implementation" when nil.
#if SPEKTR_DOCUMENT
enum SpektrScan {
    static func luminance(_ image: PixelImage) -> [UInt8]? {
        let n = image.pixels.count
        guard image.height > 0, image.width > 0,
              image.width <= 8_000_000 / image.height, n == image.width * image.height else { return nil }
        var values = [UInt8](repeating: 0, count: n)
        var written: Int64 = -1
        let status = image.pixels.withUnsafeBufferPointer { source in
            values.withUnsafeMutableBufferPointer { destination in
                spektr_luma(source.baseAddress, Int64(n), destination.baseAddress, Int64(n), &written)
            }
        }
        guard status == 0, written == Int64(n) else { return nil }
        return values
    }
}
#endif

#if SPEKTR_VOICE
enum SpektrVoice {
    static func waveBars(_ samples: [Double], count: Int) -> ([Double], Double)? {
        // The native ABI caps both dimensions at INT32_MAX. The product then fits in Int64.
        guard count > 0, count <= Int(Int32.max), samples.count <= Int(Int32.max) else { return nil }
        var bars = [Double](repeating: 0, count: count)
        var peak = 0.0001
        let status = samples.withUnsafeBufferPointer { source in
            bars.withUnsafeMutableBufferPointer { destination in
                spektr_wavebars(source.baseAddress, Int64(source.count), destination.baseAddress,
                                Int64(destination.count), &peak)
            }
        }
        guard status == 0, peak.isFinite, peak >= 0.0001 else { return nil }
        return (bars, peak)
    }
}
#endif

#if SPEKTR_QUALITY
enum SpektrQuality {
    static func classify(rtt: Double?, kbps: Double?) -> String? {
        if let value = rtt, !value.isFinite || value < 0 { return nil }
        if let value = kbps, !value.isFinite || value < 0 { return nil }
        var tier: Int64 = -1
        guard spektr_network_tier(rtt ?? -1, kbps ?? -1, &tier) == 0 else { return nil }
        switch tier {
        case 0: return "slow"
        case 1: return "medium"
        case 2: return "fast"
        default: return nil
        }
    }
}
#endif

#if SPEKTR_ROUTE
enum SpektrRoute {
    static func choose(_ current: String?, _ rtt: [(String, ServerPool.Rtt)]) -> String? {
        // Bound temporary memory to 64 × 8 bytes. Larger lists use the unchanged Swift rule.
        guard !rtt.isEmpty, rtt.count <= 64 else { return nil }
        return withUnsafeTemporaryAllocation(of: Double.self, capacity: rtt.count) { times -> String? in
            var selected: Int64 = -1
            for (index, pair) in rtt.enumerated() {
                if selected < 0, let current, pair.0 == current { selected = Int64(index) }
                let value: Double
                switch pair.1 {
                case .dead: value = -1
                case .ms(let delay):
                    guard delay.isFinite, delay >= 0 else { return nil }
                    value = delay
                }
                times.baseAddress!.advanced(by: index).initialize(to: value)
            }
            var choice: Int64 = -1
            let status = spektr_choose(times.baseAddress, Int64(times.count), selected, &choice)
            guard status == 0, choice >= 0, choice < Int64(rtt.count),
                  case .ms = rtt[Int(choice)].1 else { return nil }
            return rtt[Int(choice)].0
        }
    }
}
#endif
