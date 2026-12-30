import Foundation

/// KBT1 stores discounted estimates for the next whole word. Keys with a
/// nonzero high limb describe a preceding token across a bounded gap.
struct WordLinkIndex: Sendable {
    private let file: Data
    private let shift: Int
    private let count: Int
    private let records: Int
    private let lists: Int
    private let priors: Int

    init(url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 24 else { throw AssociationModel.Failure.corruptModel }
        let h = data.withUnsafeBytes { (b: UnsafeRawBufferPointer) in (0..<6).map { b.linkInt($0 * 4) } }
        guard h[0] == 0x3154424b, h[1] == data.count, (1...26).contains(h[2]), h[3] > 0,
              h[4] < h[5], h[5] + 0x5200 == data.count else { throw AssociationModel.Failure.corruptModel }
        shift = 64 - h[2]
        count = h[3]
        records = 24 + ((1 << h[2]) + 1) * 4
        lists = records + count * 12
        priors = h[5]
        guard lists == h[4] else { throw AssociationModel.Failure.corruptModel }
        file = data
    }

    /// A missing row contributes no evidence. Invalid offsets fail back to
    /// the previous model without considering partially decoded rows.
    private func accumulate(_ key: UInt64, weight: Double, bytes: UnsafeRawBufferPointer,
                            scores: inout [UInt64: Double]) throws -> Double {
        let slot = Int((key &* 0x9e3779b97f4a7c15) >> shift)
        let lo = bytes.linkInt(24 + slot * 4), hi = bytes.linkInt(28 + slot * 4)
        guard lo <= hi, hi <= count, hi - lo <= 128 else { throw AssociationModel.Failure.corruptModel }
        for i in lo..<hi {
            let p = records + 12 * i
            guard bytes.linkKey(p) == key else { continue }
            let offset = bytes.linkInt(p + 8)
            guard offset >= lists && offset + 2 <= priors else { throw AssociationModel.Failure.corruptModel }
            let n = Int(bytes[offset])
            guard (1...12).contains(n), offset + 2 + 10 * n <= priors else {
                throw AssociationModel.Failure.corruptModel
            }
            for j in 0..<n {
                let pos = offset + 2 + 10 * j
                let term = bytes.linkKey(pos)
                let scale = bytes.loadUnaligned(fromByteOffset: pos + 8, as: UInt16.self).littleEndian
                let root = Double(scale) / 40000
                scores[term, default: 0] += weight * root * root
            }
            return Double(bytes[offset + 1]) / 255
        }
        return 0
    }

    private func collect(_ context: String, bytes: UnsafeRawBufferPointer) throws -> [UInt64: Double] {
        var history = [UInt64]()
        history.reserveCapacity(8)
        for s in context.unicodeScalars.suffix(8).reversed() {
            guard (0x4e00..<0xa000).contains(s.value) else { break }
            history.append(UInt64(s.value))
        }
        guard let last = history.first else { return [:] }
        var scores = [UInt64: Double](minimumCapacity: 64)
        var suffix = last
        for i in 1..<min(3, history.count) { suffix |= history[i] << (16 * i) }
        var weight = 1.0
        while suffix != 0 {
            let reliability = try accumulate(suffix, weight: weight, bytes: bytes, scores: &scores)
            weight *= 1 - 0.92 * reliability
            suffix &= UInt64.max >> (((suffix.leadingZeroBitCount >> 4) + 1) * 16)
        }
        // There's no tokenizer on the input thread. Try both possible token
        // widths and use the nearest occurrence of each distinct trigger.
        var seen = [UInt64]()
        seen.reserveCapacity(12)
        for i in 1..<min(history.count, 7) {
            var token = history[i]
            let decay = 1 / (1 + Double(i) * 0.12)
            for width in 1...min(2, history.count - i) {
                if width == 2 { token |= history[i + 1] << 16 }
                if seen.contains(token) { continue }
                seen.append(token)
                if width == 2 {
                    _ = try accumulate(1 << 48 | token, weight: 0.09 * decay, bytes: bytes, scores: &scores)
                }
                _ = try accumulate(2 << 48 | (token << 16) | last, weight: (width == 1 ? 0.06 : 0.18) * decay,
                                   bytes: bytes, scores: &scores)
            }
        }
        return scores
    }

    func evidence(after context: String) -> [UInt64: Double] {
        (try? file.withUnsafeBytes { try collect(context, bytes: $0) }) ?? [:]
    }

    /// Written usage is a separate register. Only a literal match of two or
    /// three adjacent characters can transfer its evidence into conversation.
    func collocations(after history: UInt64, allowPair: Bool) -> [UInt64: Double] {
        let pair = history & 0xffff_ffff
        guard pair > 65535 else { return [:] }
        let triple = history & 0xffff_ffff_ffff
        return (try? file.withUnsafeBytes { bytes in
            var scores = [UInt64: Double]()
            let confidence = triple == pair ? 0 : try accumulate(triple, weight: 1, bytes: bytes, scores: &scores)
            if allowPair {
                _ = try accumulate(pair, weight: 1 - 0.92 * confidence, bytes: bytes, scores: &scores)
            }
            return scores
        }) ?? [:]
    }

    private static func word(_ key: UInt64) -> String? {
        guard key > 65535 else { return nil }
        var value = ""
        for n in stride(from: 3 - (key.leadingZeroBitCount >> 4), through: 0, by: -1) {
            let c = UInt32((key >> (16 * n)) & 65535)
            guard (0x4e00..<0xa000).contains(c), let scalar = Unicode.Scalar(c) else { return nil }
            value.unicodeScalars.append(scalar)
        }
        return value
    }

    /// Reuse the suffix and lexical rows already in memory. Only consider
    /// words outside the first pass if there is independent lexical support.
    private func calibrated(_ candidates: [Ranked], baseline: [String], history: UInt64,
                            familiarity: Double, suffix: [UInt64: Double],
                            lexical: [UInt64: TopicIndex.Signal], preserve: Bool) -> [Ranked] {
        let original = baseline.prefix(9).map { $0.utf8.count <= 12 ? AssociationModel.history($0) : 0 }
        let topic = lexical.values.reduce(0.0) { max($0, $1.related) }
        let model = ContinuationRanking(familiarity: familiarity, topic: topic)
        var best = [Ranked]()
        best.reserveCapacity(10)
        func add(_ key: UInt64, prior: Int, index: Int, hit: TopicIndex.Signal) {
            guard key != 0 else { return }
            let features = rankingFeatures(key, baseline: original, history: history,
                                           suffix: suffix[key] ?? 0, lexical: hit)
            let score = preserve && prior == 0 ? Double.infinity
                : model.score(features, prior: prior, wholeWord: key > 65535)
            Self.insert(Ranked(key: key, score: score, original: index), into: &best)
        }
        for (i, item) in candidates.enumerated() {
            add(item.key, prior: i, index: item.original, hit: lexical[item.key] ?? TopicIndex.Signal())
        }
        for (key, hit) in lexical where max(hit.adjacent, hit.related) >= 0.0047 {
            guard !candidates.contains(where: { $0.key == key }) else { continue }
            add(key, prior: 9, index: 9, hit: hit)
        }
        return best
    }

    func rankingFeatures(_ key: UInt64, baseline: [UInt64], history: UInt64, suffix: Double,
                         lexical: TopicIndex.Signal) -> ContinuationRanking.Features {
        let rate = (0x4e00..<0xa000).contains(key) ? Double(file[priors + Int(key) - 0x4e00]) / 255 : 0
        return ContinuationRanking.features(key, index: baseline.firstIndex(of: key) ?? 9,
                                            leader: baseline.first ?? 0, history: history,
                                            standalone: rate, suffix: suffix, lexical: lexical)
    }

    private static let rowPrior = (1...9).map { 1.0 / pow(Double($0), 0.85) }

    /// A distant association is most useful if the preceding suffix independently
    /// supports the same word. Keep a credible first choice stable, including
    /// manually curated collocations. Re-score a full page before truncating it.
    private func fuse(_ row: [String], baseline: [String], history: UInt64, familiarity: Double?,
                      suffix: [UInt64: Double], lexical: [UInt64: TopicIndex.Signal],
                      protected: String?, limit: Int) -> [String] {
        let keys = row.map { $0.utf8.count <= 12 ? AssociationModel.history($0) : 0 }
        let first = keys.first ?? 0
        let strong = (suffix[first] ?? 0) > 0.04 || (lexical[first]?.adjacent ?? 0) > 0.03
        let preserve = strong || (protected != nil && row.first == protected)
        var best = [Ranked]()
        best.reserveCapacity(10)
        func rank(_ key: UInt64, _ index: Int, _ hit: TopicIndex.Signal) {
            let a = hit.adjacent, b = hit.related
            let common = min(b, a + (suffix[key] ?? 0))
            var score = (3.2 * a + 5 * b + 12 * common) * (strong ? 0.4 : 1.0)
            if key <= 65535 { score *= 0.5 }
            if index < 9 {
                score += Self.rowPrior[index]
                if index == 0 { score += preserve ? 20 : -0.12 }
            } else if score < 0.025 { return }
            Self.insert(Ranked(key: key, score: score, original: index), into: &best)
        }
        for i in keys.indices { rank(keys[i], i, lexical[keys[i]] ?? TopicIndex.Signal()) }
        for (key, hit) in lexical where key > 65535 && !keys.contains(key) { rank(key, 9, hit) }
        if let familiarity, keys.allSatisfy({ $0 != 0 }) {
            best = calibrated(best, baseline: baseline, history: history, familiarity: familiarity,
                              suffix: suffix, lexical: lexical, preserve: protected != nil && row.first == protected)
        }
        var result = [String]()
        result.reserveCapacity(min(9, limit))
        for item in best.prefix(limit) {
            if item.original == 9 && (0x4e00..<0xa000).contains(item.key) {
                result.append(String(Unicode.Scalar(UInt32(item.key))!))
                continue
            }
            guard let text = item.original < 9 ? row[item.original] : Self.word(item.key)
            else { return Array(row.prefix(limit)) }
            result.append(text)
        }
        return result
    }

    private struct Ranked {
        let key: UInt64
        let score: Double
        let original: Int
    }

    private static func insert(_ item: Ranked, into best: inout [Ranked]) {
        if best.count >= 9, let last = best.last, last.score > item.score { return }
        let index = best.firstIndex { current in
            if current.score != item.score { return current.score < item.score }
            if current.original != item.original { return current.original > item.original }
            return current.key > item.key
        } ?? best.count
        if index < 9 {
            best.insert(item, at: index)
            if best.count > 9 { best.removeLast() }
        }
    }

    // Decaying rank prior for dictionary and character predictions. The
    // entire row is scored even for a smaller visible page.
    private static let prior = (1...9).map { 0.19 / pow(Double($0), 0.8) }

    func rerank(_ context: String, baseline: [String], limit: Int,
                recent: ContinuationMemory.RecentWords? = nil,
                signals: [UInt64: TopicIndex.Signal] = [:], protected: String? = nil,
                familiarity: Double? = nil, retrieved: [UInt64: Double]? = nil) -> [String] {
        guard limit > 0 else { return [] }
        let scores = retrieved ?? evidence(after: context)
        guard !signals.isEmpty else {
            return rerankSuffix(context, scores: scores, baseline: baseline, limit: limit, recent: recent)
        }
        let row = rerankSuffix(context, scores: scores, baseline: baseline, limit: 9, recent: recent)
        return fuse(row, baseline: baseline, history: AssociationModel.history(context), familiarity: familiarity,
                    suffix: scores, lexical: signals, protected: protected, limit: limit)
    }

    private func rerankSuffix(_ context: String, scores: [UInt64: Double], baseline: [String], limit: Int,
                              recent: ContinuationMemory.RecentWords?) -> [String] {
        guard !scores.isEmpty else { return Array(baseline.prefix(limit)) }
        let keep = min(3, baseline.count)
        var best = [Ranked]()
        best.reserveCapacity(10)
        // Let one recently used content word return from below the
        // visible page. Require independent corpus support for the word.
        var topical: UInt64 = 0
        var bonus = 0.0
        if let recent {
            for (key, value) in scores where value >= 0.001 {
                let boost = recent.boost(key) * min(1, value * 300)
                if boost > bonus || (boost == bonus && key < topical) {
                    topical = key
                    bonus = boost
                }
            }
        }
        let keys = baseline.prefix(9).map { $0.utf8.count <= 12 ? AssociationModel.history($0) : 0 }
        let tail = AssociationModel.history(context) & 0xffff_ffff
        for i in keys.indices {
            let key = keys[i]
            // Frequent stems such as 什 rarely stand alone at a word boundary.
            let boost: Double
            if (0x4e00..<0xa000).contains(key) {
                let rate = min(0.9, Double(file[priors + Int(key) - 0x4e00]) / 255)
                boost = max(1.0, 1.6 * (1 + 1.3 * (rate - 0.35)))
            } else if key > 65535 && key == tail {
                // A repeated expression is often a valid continuation.
                boost = 1.6
            } else {
                boost = scores[key] == nil && key <= UInt32.max ? 0.75 : 1
            }
            let evidence = (scores[key] ?? 0) * (key > UInt32.max ? 1.9 : 1)
            let score = Self.prior[i] * boost + evidence + (key == topical ? bonus : 0)
            Self.insert(Ranked(key: key, score: score, original: i), into: &best)
        }
        for (key, value) in scores {
            let score = value * (key > UInt32.max ? 1.9 : 1) + (key == topical ? bonus : 0)
            if score >= 0.012 && !keys.contains(key) {
                Self.insert(Ranked(key: key, score: score, original: 9), into: &best)
            }
        }
        var result = Array(baseline.prefix(keep))
        // Expand a strongly supported stem in place, retaining the short form
        // as an alternative. Unrelated partial matches cannot steal first place.
        if let first = result.first, let leader = best.first, leader.key > UInt32.max,
           leader.score >= 0.24, let word = Self.word(leader.key), word.hasPrefix(first), word != first,
           !word.unicodeScalars.allSatisfy({ $0 == word.unicodeScalars.first }) {
            result.removeAll { $0 == word }
            result.insert(word, at: 0)
        }
        for item in best where result.count < limit {
            if item.original < keep { continue }
            guard let word = item.original < 9 ? baseline[item.original] : Self.word(item.key)
            else { return Array(baseline.prefix(limit)) }
            if !result.contains(word) { result.append(word) }
        }
        return Array(result.prefix(limit))
    }
}

private extension UnsafeRawBufferPointer {
    @inline(__always) func linkInt(_ position: Int) -> Int {
        Int(loadUnaligned(fromByteOffset: position, as: UInt32.self).littleEndian)
    }
    @inline(__always) func linkKey(_ position: Int) -> UInt64 {
        loadUnaligned(fromByteOffset: position, as: UInt64.self).littleEndian
    }
}
