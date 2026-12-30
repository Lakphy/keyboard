import Foundation

// Compile against a temporary copy of WordMemory with automatic scheduling
// removed. The measured Swift dot product and BNNS execution stay identical.
@main struct MeasureWordMemory {
    static func main() throws {
        let file = URL(filePath: CommandLine.arguments[1])
        let simd = try WordMemory(url: file), bnns = try WordMemory(url: file)
        let started = DispatchTime.now().uptimeNanoseconds
        bnns.compile()
        let compile = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e6
        guard !simd.accelerated, bnns.accelerated else { throw CocoaError(.executableLoad) }
        let inputs = ["我今天想吃", "周末打算和家人一起出去", "请在出发前检查您的", "他刚刚从外地回来想在家里好好",
                      "在电脑上写代码的时候", "会议结束后我们决定", "这几天的天气预报说", "把整理好的材料发给"]
        for text in inputs {
            let a = simd.prediction(after: text)!, b = bnns.prediction(after: text)!
            precondition(a.ranked.map(\.key) == b.ranked.map(\.key))
            precondition(zip(a.scores, b.scores).allSatisfy { abs($0 - $1) < 0.0003 })
        }
        print("backend\tround\tn\tp50_us\tp95_us\tp99_us\tcompile_ms")
        var checksum: Float = 0
        for r in 0...5 {
            for i in [r % 2, 1 - r % 2] {
                let m = i == 0 ? simd : bnns
                var samples = [UInt64]()
                for j in 0..<400 {
                    let text = inputs[j % inputs.count]
                    let start = DispatchTime.now().uptimeNanoseconds
                    let result = m.prediction(after: text)!
                    checksum += result.ranked[0].score
                    samples.append(DispatchTime.now().uptimeNanoseconds - start)
                }
                samples.sort()
                if r > 0 {
                    print(i == 0 ? "simd" : "bnns", r, samples.count, Double(samples[199]) / 1000,
                          Double(samples[379]) / 1000, Double(samples[395]) / 1000,
                          i == 0 ? 0.0 : compile, separator: "\t")
                }
            }
        }
        precondition(!simd.accelerated && bnns.accelerated && checksum.isFinite)
    }
}
