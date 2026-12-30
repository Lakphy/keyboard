/// A listwise calibration of the nine strongest homophones. The lexical
/// frequency stays fixed. Only the other four signals learn a residual.
/// Rebuild with Tools/Language/InitialsRanker/train.py.
enum InitialsRanker {
    struct Entry {
        let key: UInt64
        let score: Double
        let prior: Float
        let lift: Float
        let link: Float
        let cue: Float
        var frequency: Float = 0
        var crossing: Float = 0
        var intrinsic: Float = 0

        var features: SIMD4<Double> { SIMD4(Double(prior), Double(lift), Double(link), Double(cue)) }
    }

    static let weights = SIMD4<Double>(-0.160874, -0.016129, 0.022843, -0.635008)

    static func promotion(_ row: [Entry], weights: SIMD4<Double>) -> Int {
        // Respect curated links and strong compound matches. Only a near
        // tie in the first five can change the leader, never membership.
        guard row.count > 1, row[0].cue < 6.5, row[0].score - row[1].score <= 2 else { return 0 }
        func calibrated(_ entry: Entry) -> Double {
            entry.score + 0.6 * (weights * entry.features).sum()
        }
        var best = calibrated(row[0]) + 0.2
        var index = 0
        for i in 1..<min(row.count, 5) {
            guard row[0].score - row[i].score <= 2 else { break }
            let score = calibrated(row[i])
            if score > best { index = i; best = score }
        }
        return index
    }

    static func promote(_ row: inout [Entry], neural: NeuralRanker? = nil,
                        history: UInt64 = 0, length: Int = 0) {
        let base = promotion(row, weights: weights)
        let index = neural?.promotion(row, baseline: base, history: history, length: length) ?? base
        if index != 0 { row.insert(row.remove(at: index), at: 0) }
    }
}
