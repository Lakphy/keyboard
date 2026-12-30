import Foundation

/// Negative lookup filter for packed Han words. Every positive still
/// goes through its exact dictionary, including collisions and stale bits.
struct TermFilter: Sendable {
    private var bits = SIMD8<UInt64>.zero

    @inline(__always) private static func slot(_ word: UInt64) -> Int {
        Int((word &* 0x9e3779b97f4a7c15) >> 55)
    }

    @inline(__always) mutating func insert(_ word: UInt64) {
        let i = Self.slot(word)
        bits[i >> 6] |= UInt64(1) &<< i
    }

    @inline(__always) func mayContain(_ word: UInt64) -> Bool {
        let i = Self.slot(word)
        return bits[i >> 6] & (UInt64(1) &<< i) != 0
    }
}

/// KBR1. Input feature and output word vectors share a directory, but are
/// never interchangeable. A key group contains whole, verified readings only.
struct InitialsIndex: Sendable {
    let neural: NeuralRanker?
    let grammar: InitialsGrammar?
    let expert: ExpertRanker?
    private let file: Data
    private let directory: Int
    private let count: Int
    private let start: Int
    private let shift: Int
    private static let stride = 112

    init(url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 24 else { throw AssociationModel.Failure.corruptModel }
        let h = data.withUnsafeBytes { (b: UnsafeRawBufferPointer) in (0..<6).map { b.rankInt(4 * $0) } }
        guard h[0] == 0x3152424B, h[1] == data.count, (1...24).contains(h[2]),
              h[3] > 0, h[4] < h[1], h[5] == 96 else { throw AssociationModel.Failure.corruptModel }
        shift = 64 - h[2]
        directory = 24 + ((1 << h[2]) + 1) * 4
        count = h[3]
        start = h[4]
        guard directory + 16 * count == start, (data.count - start).isMultiple(of: Self.stride)
        else { throw AssociationModel.Failure.corruptModel }
        file = data
        let path = url.deletingLastPathComponent().appending(path: "neural.kbn")
        neural = try? NeuralRanker(url: path)
        expert = try? ExpertRanker(url: url.deletingLastPathComponent().appending(path: "expert.kbe"))
        grammar = try? InitialsGrammar(url: url.deletingLastPathComponent().appending(path: "domains.kba"))
    }

    private func rows(_ key: UInt64, _ b: UnsafeRawBufferPointer) throws -> Range<Int>? {
        let slot = Int((key &* 0x9e3779b97f4a7c15) >> shift)
        let lo = b.rankInt(24 + 4 * slot), hi = b.rankInt(28 + 4 * slot)
        guard lo <= hi, hi <= count, hi - lo <= 64 else { throw AssociationModel.Failure.corruptModel }
        for i in lo..<hi {
            let p = directory + 16 * i
            guard b.rankKey(p) == key else { continue }
            let offset = b.rankInt(p + 8), n = b.rankInt(p + 12)
            let end = start + offset + n * Self.stride
            guard (1...4096).contains(n), offset.isMultiple(of: Self.stride), end <= b.count
            else { throw AssociationModel.Failure.corruptModel }
            return (start + offset)..<end
        }
        return nil
    }

    // Six independent accumulators make the inner product cheap even for
    // hundreds of homophones. Only the selected terms are converted to String.
    private struct Vector {
        var a = SIMD16<Float>.zero, b = SIMD16<Float>.zero
        var c = SIMD16<Float>.zero, d = SIMD16<Float>.zero
        var e = SIMD16<Float>.zero, f = SIMD16<Float>.zero

        mutating func add(_ bytes: UnsafeRawBufferPointer, _ p: Int, weight: Float) {
            let gain = weight * bytes.rankScale(p)
            a += bytes.lanes(p + 16) * gain
            b += bytes.lanes(p + 32) * gain
            c += bytes.lanes(p + 48) * gain
            d += bytes.lanes(p + 64) * gain
            e += bytes.lanes(p + 80) * gain
            f += bytes.lanes(p + 96) * gain
        }

        func dot(_ bytes: UnsafeRawBufferPointer, _ p: Int) -> Float {
            let gain = bytes.rankScale(p)
            guard gain > 0 else { return 0 }
            let ab = a * bytes.lanes(p + 16) + b * bytes.lanes(p + 32)
            let cd = c * bytes.lanes(p + 48) + d * bytes.lanes(p + 64)
            let ef = e * bytes.lanes(p + 80) + f * bytes.lanes(p + 96)
            return (ab + cd + ef).sum() * gain
        }
    }

    private func encode(_ context: String, bytes: UnsafeRawBufferPointer) throws -> Vector? {
        var h = [UInt64]()
        h.reserveCapacity(12)
        for s in context.unicodeScalars.suffix(12).reversed() {
            guard (0x4e00..<0xa000).contains(s.value) else { break }
            h.append(UInt64(s.value))
        }
        guard let last = h.first else { return nil }
        var vector = Vector()
        func add(_ kind: UInt64, _ key: UInt64, _ weight: Float) throws {
            if let row = try rows(kind << 48 | key, bytes) {
                guard row.count == Self.stride, bytes.rankKey(row.lowerBound) == key
                else { throw AssociationModel.Failure.corruptModel }
                vector.add(bytes, row.lowerBound, weight: weight)
            }
        }
        try add(1, last, 0.76)
        if h.count >= 2 {
            try add(3, h[1], 0.50)
            let suffix = h[1] << 16 | last
            try add(1, suffix, 0.81)
            if h.count >= 3 {
                try add(1, h[2] << 32 | suffix, 0.63)
                try add(6, h[2], 0.35)
                try add(5, h[2] << 16 | h[1], 0.50)
            }
        }
        for i in 1..<h.count {
            let decay = 1 / (1 + 0.10 * Float(i))
            try add(2, h[i], 0.35 * decay)
            if i + 1 < h.count { try add(2, h[i + 1] << 16 | h[i], 0.61 * decay) }
        }
        return vector
    }

    struct Match {
        var word: UInt64
        var frequency: Float
        var prior: Float
        var lift: Float
    }

    func matches(_ letters: [UInt8], after context: String) -> [Match] {
        var result = [Match]()
        forEachMatch(letters, after: context) { term, count in
            if result.isEmpty { result.reserveCapacity(count) }
            result.append(term)
        }
        return result
    }

    /// Stream homophones in directory order so rankers can keep just their
    /// winners. The full group size is available to callers retaining a row.
    @inline(__always)
    func forEachMatch(_ letters: [UInt8], after context: String, _ visit: (Match, Int) -> Void) {
        guard (2...4).contains(letters.count) else { return }
        let code = letters.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        do {
            try file.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                guard let group = try rows(4 << 48 | code, bytes),
                      let vector = try encode(context, bytes: bytes) else { return }
                let count = group.count / Self.stride
                for p in Swift.stride(from: group.lowerBound, to: group.upperBound, by: Self.stride) {
                    let key = bytes.rankKey(p)
                    let frequency = bytes.rankLog(p + 8)
                    let prior = bytes.rankLog(p + 10)
                    let lift = vector.dot(bytes, p)
                    visit(Match(word: key, frequency: frequency, prior: prior, lift: lift), count)
                }
            }
        } catch { return }
    }

    /// Several partial spellings can share a single context embedding.
    /// The caller supplies packed 2–4 letter keys in priority order.
    func readings(_ codes: some Collection<UInt64>, after context: String,
                  wanted: Set<UInt64>? = nil) -> [Match] {
        guard wanted?.isEmpty != true else { return [] }
        // The large two-letter groups contain hundreds of homophones. A
        // pair of bit tests skips most Set probes. Verify every survivor.
        var starts: UInt64 = 0, ends: UInt64 = 0
        if let wanted {
            for key in wanted {
                starts |= 1 << ((key >> 16) & 63)
                ends |= 1 << (key & 63)
            }
        }
        do {
            return try file.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> [Match] in
                guard let vector = try encode(context, bytes: bytes) else { return [] }
                var result = [Match]()
                for code in codes where code > 255 && code <= UInt32.max {
                    guard let group = try rows(4 << 48 | code, bytes) else { continue }
                    if result.isEmpty { result.reserveCapacity(wanted?.count ?? (group.count / Self.stride)) }
                    for p in Swift.stride(from: group.lowerBound, to: group.upperBound, by: Self.stride) {
                        let key = bytes.rankKey(p)
                        if let wanted {
                            guard ends & (1 << (key & 63)) != 0, starts & (1 << ((key >> 16) & 63)) != 0,
                                  wanted.contains(key), !result.contains(where: { $0.word == key }) else { continue }
                        }
                        let frequency = bytes.rankLog(p + 8)
                        let prior = bytes.rankLog(p + 10)
                        let lift = vector.dot(bytes, p)
                        result.append(Match(word: key, frequency: frequency, prior: prior, lift: lift))
                        if result.count == wanted?.count { return result }
                    }
                }
                return result
            }
        } catch { return [] }
    }

    static func text(_ key: UInt64, length: Int) -> String? {
        guard (2...4).contains(length), key >> (length * 16) == 0 else { return nil }
        var text = ""
        for i in (0..<length).reversed() {
            let ch = UInt32((key >> (16 * i)) & 65535)
            guard (0x4e00..<0xa000).contains(ch), let scalar = Unicode.Scalar(ch) else { return nil }
            text.unicodeScalars.append(scalar)
        }
        return text
    }
}

private extension UnsafeRawBufferPointer {
    @inline(__always) func rankInt(_ p: Int) -> Int { Int(loadUnaligned(fromByteOffset: p, as: UInt32.self).littleEndian) }
    @inline(__always) func rankKey(_ p: Int) -> UInt64 { loadUnaligned(fromByteOffset: p, as: UInt64.self).littleEndian }
    @inline(__always) func rankLog(_ p: Int) -> Float {
        Float(loadUnaligned(fromByteOffset: p, as: UInt16.self).littleEndian) / 1024
    }
    @inline(__always) func rankScale(_ p: Int) -> Float {
        let scale = Float(bitPattern: loadUnaligned(fromByteOffset: p + 12, as: UInt32.self).littleEndian)
        return scale > 0 && scale < 1 ? scale : 0
    }
    @inline(__always) func lanes(_ p: Int) -> SIMD16<Float> {
        SIMD16<Float>(loadUnaligned(fromByteOffset: p, as: SIMD16<Int8>.self))
    }
}

extension InitialsIndex {
    // Capture familiar readings before score pruning. A word outside the
    // generic shortlist can still win via the user's topic model. This
    // replaces a second embedding, directory scan and per-keystroke Set.
    final class FamiliarMatches {
        let profile: ContinuationMemory.Familiar
        private(set) var readings = [Match]()

        init(_ profile: ContinuationMemory.Familiar) { self.profile = profile }

        func consider(_ term: Match) {
            guard profile.strength(term.word) > 0.42,
                  !readings.contains(where: { $0.word == term.word }) else { return }
            readings.append(term)
        }
    }

    func shortlist(_ letters: [UInt8], after context: String, cues: [UInt64: Double],
                   semantic: [UInt64: Double], predicate: UInt64,
                   model: AssociationModel, expand: Bool = false, familiar: FamiliarMatches? = nil) -> [InitialsRanker.Entry] {
        let limit = expand ? InitialsGrammar.reserve : 9
        let length = letters.count
        let history = AssociationModel.history(context)
        var top = [InitialsRanker.Entry]()
        top.reserveCapacity(limit + 1)
        // Two-letter codes can have thousands of homophones, yet only
        // a handful share a topic or a direct collocation with the prefix.
        var hintFilter = TermFilter(), linkFilter = TermFilter()
        let filter = length == 2
        if filter {
            for key in cues.keys { hintFilter.insert(key) }
            for key in semantic.keys { linkFilter.insert(key) }
        }
        forEachMatch(letters, after: context) { term, _ in
            familiar?.consider(term)
            let key = term.word
            let cue = !filter || hintFilter.mayContain(key) ? cues[key] ?? 0 : 0
            let link = !filter || linkFilter.mayContain(key) ? 0.65 * (semantic[key] ?? 0) : 0
            let evidence = max(cue, link) + 0.2 * min(cue, link)
            // Sampled softmax estimates conditional lift, so restore the word
            // prior once. Interpolate with dictionary frequency for rare terms.
            let prior = term.prior == 0 ? 0.76 * term.frequency - 1.5
                : 0.4 * term.frequency + 0.65 * term.prior
            var score = Double(prior + 0.85 * term.lift) + evidence
            // Branch and bound. The residual is clamped to at most 1.8.
            // Skip random character-model reads once a word cannot place.
            if top.count == limit && score + 1.8 < top[limit - 1].score { return }
            let intrinsic = model.gain(history: 0, next: key, length: length)
            var cross = model.gain(history: history, next: key, length: length) - intrinsic
            if predicate != 0 {
                let verb = model.gain(history: predicate, next: key, length: length) - intrinsic
                cross = max(cross, min(7, verb - 0.5))
            }
            score += 0.225 * max(-2, min(8, cross))
            guard top.count < limit || score > top[limit - 1].score else { return }
            let place = top.firstIndex { $0.score < score } ?? top.count
            let entry = InitialsRanker.Entry(key: key, score: score, prior: term.prior,
                                             lift: term.lift, link: Float(link), cue: Float(cue),
                                             frequency: term.frequency, crossing: Float(cross),
                                             intrinsic: Float(intrinsic))
            top.insert(entry, at: place)
            if top.count > limit { top.removeLast() }
        }
        return top
    }
}

extension InitialsIndex {
    struct Neighbor {
        let key: UInt64
        let value: Float
        let lift: Float
    }

    /// Probe the most frequent words and the six nearest spherical clusters.
    /// No-key lookup stays bounded as the phonetic dictionary grows.
    func neighbors(after context: String) -> [Neighbor] {
        do {
            return try file.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> [Neighbor] in
                guard let centers = try rows(8 << 48, bytes), centers.count == 128 * Self.stride,
                      let common = try rows(7 << 48, bytes), common.count == 128 * Self.stride,
                      let vector = try encode(context, bytes: bytes) else { return [] }
                var top = [Neighbor]()
                top.reserveCapacity(7)
                func scan(_ group: Range<Int>) {
                    for p in Swift.stride(from: group.lowerBound, to: group.upperBound, by: Self.stride) {
                        let lift = vector.dot(bytes, p)
                        let value = lift + bytes.rankLog(p + 10)
                        if top.count == 6 && value <= top[5].value { continue }
                        let at = top.firstIndex { $0.value < value } ?? top.count
                        top.insert(Neighbor(key: bytes.rankKey(p), value: value, lift: lift), at: at)
                        if top.count > 6 { top.removeLast() }
                    }
                }
                scan(centers)
                let clusters = top
                top.removeAll(keepingCapacity: true)
                scan(common)
                for cluster in clusters where cluster.key < 128 {
                    if let group = try rows(9 << 48 | cluster.key, bytes) { scan(group) }
                }
                return top
            }
        } catch { return [] }
    }
}

extension InitialsIndex {
    /// Read only the vectors for words the decoder actually found at this
    /// edge. Computing the entire initials group here is wasteful when an
    /// exact spelling has narrowed hundreds of readings down to two or three.
    func wordLifts(_ key: ArraySlice<UInt8>, head: Word, options: [Word],
                   after context: @autoclosure () -> String) -> [UInt64: Double]? {
        let count = head.boundaries.nonzeroBitCount
        guard (2...4).contains(count) else { return nil }
        var code: UInt64 = 4 << 48
        var spelling: UInt64 = 0
        for (i, c) in key.enumerated() where head.boundaries & (1 << i) != 0 {
            spelling = (spelling << 8) | UInt64(c)
        }
        code |= spelling
        return try? file.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> [UInt64: Double]? in
            guard let range = try rows(code, bytes) else { return nil }
            var wanted: [UInt64] = []
            var ends: UInt64 = 0
            for word in options.prefix(14) where word.match == head.match && word.boundaries == head.boundaries
                    && word.text.utf8.count == count * 3 {
                let id = AssociationModel.history(word.text)
                wanted.append(id)
                ends |= 1 << (id & 63)
            }
            guard !wanted.isEmpty else { return nil }
            var vector: Vector?
            var result = [UInt64: Double]()
            for p in Swift.stride(from: range.lowerBound, to: range.upperBound, by: Self.stride) {
                let word = bytes.rankKey(p)
                guard ends & (1 << (word & 63)) != 0, wanted.contains(word),
                      bytes.rankLog(p + 10) > 0 else { continue }
                if vector == nil { vector = try encode(context(), bytes: bytes) }
                guard let vector else { return nil }
                result[word] = Double(vector.dot(bytes, p))
                if result.count == wanted.count { break }
            }
            return result
        }
    }
}
