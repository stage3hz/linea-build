import CoreGraphics
import Foundation
import Darwin
import Dispatch

// Reproduce VoicePreviewPanel.wavePath in Voice/RecordParts.swift, lines 919-941
// (base 55b0d40). Synthetic, finite samples in 0...1. No microphone or files.
private typealias Wave = (bars: [Double], loudest: Double)

@inline(never)
private func makeBars(_ samples: [Double], _ count: Int, _ method: Int) -> Wave {
    var bars = [Double](repeating: 0, count: count)
    if method == 0 {
        if !samples.isEmpty {
            for (index, sample) in samples.enumerated() {
                let slot = min(count - 1, index * count / samples.count)
                bars[slot] = max(bars[slot], sample)
            }
        }
        let loudest = max(0.0001, bars.max() ?? 0)
        return (bars,loudest)
    }
    var loudest = 0.0001
    if method == 1 {
        var start = 0
        for bar in 0..<count {
            let stop = ((bar + 1) * samples.count + count - 1) / count
            var peak = 0.0
            for i in start..<stop { peak = max(peak,samples[i]) }
            bars[bar] = peak
            loudest = max(loudest,peak)
            start = stop
        }
    } else {
        let status = samples.withUnsafeBufferPointer { src in
            bars.withUnsafeMutableBufferPointer { dst in
                spektr_wavebars(src.baseAddress, Int64(src.count), dst.baseAddress,
                                Int64(dst.count), &loudest)
            }
        }
        precondition(status == 0 && loudest >= 0.0001)
    }
    return (bars,loudest)
}

@inline(never)
private func wavePath(_ samples: [Double], _ size: CGSize, _ method: Int) -> CGPath {
    let path = CGMutablePath()
    let count = Int(floor(size.width / 3))
    guard count > 0 else { return path }
    let (bars,loudest) = makeBars(samples,count,method)
    for index in 0..<count {
        let x = CGFloat(index) * 3
        let height = min(12, CGFloat(bars[index] / loudest) * 12)
        if height <= 2 {
            path.addEllipse(in: CGRect(x: x, y: (size.height - 2) / 2, width: 2, height: 2))
        } else {
            path.addRoundedRect(in: CGRect(x: x, y: (size.height - height) / 2, width: 2, height: height), cornerWidth: 1, cornerHeight: 1)
        }
    }
    return path
}

private func levels(_ n: Int, _ seed: Int) -> [Double] {
    var state = UInt64(seed)
    var result = [Double]()
    result.reserveCapacity(n)
    for _ in 0..<n {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        result.append(Double(state >> 32) / 4294967295.0)
    }
    return result
}

private func checkBars(_ samples: [Double], _ count: Int) {
    let ref = makeBars(samples,count,0)
    for method in [1,2] {
        let alt = makeBars(samples,count,method)
        precondition(alt.bars == ref.bars && alt.loudest == ref.loudest)
    }
}

// Vary the input and consume each result. The "path" case includes allocating
// and filling CGPath and checking isEmpty. No layout or on-screen rendering.
@inline(never)
private func waveBatch(_ data: [[Double]], _ method: Int, _ path: Bool, _ reps: Int) -> Double {
    var check = 0.0
    let size = CGSize(width:312,height:13)
    for i in 0..<reps {
        let samples = data[i & 7]
        if path {
            let result = wavePath(samples,size,method)
            if !result.isEmpty { check += 1 }
        } else {
            let wave = makeBars(samples,104,method)
            check += wave.bars[i % 104] + wave.loudest
        }
    }
    return check
}

func runWaveStudy() {
    var cases = 0
    for n in [0,1,2,7,60,103,104,105,600,6000,20000] {
        for count in [1,2,7,104,165] {
            for x in [levels(n,47),[Double](repeating:0,count:n),[Double](repeating:1,count:n)] {
                checkBars(x,count)
                cases += 1
            }
        }
    }
    let orders = [[0,1,2],[2,1,0],[1,2,0],[0,2,1],[2,0,1],[1,0,2]]
    let names = ["original","swift","spektr"]
    for n in [60,600,6000,20000] {
        let data = (1...8).map { levels(n,$0) }
        for x in data { checkBars(x,104); cases += 1 }
        for path in [false,true] {
            let label = path ? "path" : "bars"
            let reps = path ? 24 : min(4096, max(96, 2_000_000/n))
            let ref = waveBatch(data,0,path,reps)
            for method in 1...2 { precondition(waveBatch(data,method,path,reps) == ref) }
            var logs = [String]()
            for round in 0..<12 {
                for method in orders[round % 6] {
                    let wall = DispatchTime.now().uptimeNanoseconds
                    let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                    let check = waveBatch(data,method,path,reps)
                    let cpuNS = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu
                    let wallNS = DispatchTime.now().uptimeNanoseconds - wall
                    precondition(check == ref)
                    logs.append("WAVE \(label) \(n) \(round) \(names[method]) \(reps) \(wallNS) \(cpuNS)")
                }
            }
            for line in logs { print(line) }
        }
    }
    print("SPEKTR_WAVE_OK cases=\(cases) bars=104")
}
