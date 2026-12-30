import Foundation

/// KBA1 supplies syntax and written-language evidence. KBA2 also stores
/// whole-word statistics and directed associations in the same mapping.
struct InitialsGrammar: Sendable {
    private struct Table: Sendable {
        let offset, count, bits, keyWidth, valueWidth: Int

        var keys: Int { offset + ((1 << bits) + 1) * 4 }
        var values: Int { keys + count * keyWidth }
        var end: Int { values + count * valueWidth }

        func valid(_ bytes: UnsafeRawBufferPointer) -> Bool {
            count > 0 && bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self) == 0
                && bytes.loadUnaligned(fromByteOffset: keys - 4, as: UInt32.self) == count
        }

        func find(_ key: UInt64, _ bytes: UnsafeRawBufferPointer) -> Int? {
            let bucket = Int((key &* 0x9e3779b97f4a7c15) >> (64 - bits))
            let p = offset + 4 * bucket
            let lo = Int(bytes.loadUnaligned(fromByteOffset: p, as: UInt32.self))
            let hi = Int(bytes.loadUnaligned(fromByteOffset: p + 4, as: UInt32.self))
            guard lo < hi, hi <= count, hi - lo <= 64 else { return nil }
            for i in lo..<hi {
                let pos = keys + keyWidth * i
                let stored = keyWidth == 8 ? bytes.loadUnaligned(fromByteOffset: pos, as: UInt64.self)
                    : UInt64(bytes.loadUnaligned(fromByteOffset: pos, as: UInt32.self))
                if stored == key { return values + valueWidth * i }
            }
            return nil
        }
    }

    private let file: Data
    private let terms, syntax, phrases: Table
    private let lexical, topics: Table?
    static let reserve = 16
    var hasTopics: Bool { topics != nil }

    init(url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 16 else { throw AssociationModel.Failure.corruptModel }
        let header = data.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            (0..<4).map { Int(b.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)) }
        }
        let t = Table(offset: 16 + 65536, count: header[1], bits: 17, keyWidth: 8, valueWidth: 2)
        let s = Table(offset: t.end, count: header[2], bits: 15, keyWidth: 4, valueWidth: 32)
        let p = Table(offset: s.end, count: header[3], bits: 19, keyWidth: 8, valueWidth: 1)
        guard p.end <= data.count, data.withUnsafeBytes({ t.valid($0) && s.valid($0) && p.valid($0) })
        else { throw AssociationModel.Failure.corruptModel }
        switch header[0] {
        case 0x3141424b:
            guard p.end == data.count else { throw AssociationModel.Failure.corruptModel }
            lexical = nil
            topics = nil
        case 0x3241424b:
            guard p.end + 8 <= data.count else { throw AssociationModel.Failure.corruptModel }
            let (words, links) = data.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                (Int(b.loadUnaligned(fromByteOffset: p.end, as: UInt32.self)),
                 Int(b.loadUnaligned(fromByteOffset: p.end + 4, as: UInt32.self)))
            }
            let w = Table(offset: p.end + 8, count: words, bits: 17, keyWidth: 8, valueWidth: 2)
            let l = Table(offset: w.end, count: links, bits: 20, keyWidth: 8, valueWidth: 1)
            guard l.end == data.count, data.withUnsafeBytes({ w.valid($0) && l.valid($0) })
            else { throw AssociationModel.Failure.corruptModel }
            lexical = w
            topics = l
        default:
            throw AssociationModel.Failure.corruptModel
        }
        terms = t
        syntax = s
        phrases = p
        file = data
    }

    private func evidence(_ word: UInt64, _ tags: Int?, _ history: UInt64, _ length: Int,
                          _ b: UnsafeRawBufferPointer) -> (Double, Double, Double) {
        var frequency = 0.0, pos = 0.0
        if let at = terms.find(word, b) {
            let token = b.loadUnaligned(fromByteOffset: at, as: UInt16.self)
            frequency = Double(token >> 5) / 128
            if let tags { pos = Double(Int8(bitPattern: b[tags + Int(token & 31)])) / 24 }
        }
        let key = (history << 32) | (word >> (16 * (length - 2)))
        let hit = phrases.find(key, b) ?? phrases.find(key & 0xffff_ffff_ffff, b)
        let boundary = hit.map { Double(b[$0]) / 24 } ?? 0
        return (frequency, pos, boundary)
    }

    func promote(_ row: inout [InitialsRanker.Entry], after context: String, history: UInt64, length: Int) {
        guard history >> 48 != 0, (2...4).contains(length), row.count > 1,
              row[0].cue < 6.5, row[0].score - row[1].score <= 4 else { return }
        let winner = file.withUnsafeBytes { (b: UnsafeRawBufferPointer) -> Int in
            var bias = 0
            for scalar in context.unicodeScalars.suffix(12).reversed() {
                guard (0x4e00...0x9fff).contains(scalar.value) else { break }
                bias += Int(Int8(bitPattern: b[16 + Int(scalar.value)]))
            }
            let written = min(1, max(0, 0.63 + Double(bias) / (64 * 7)))
            let tags = syntax.find(history & 0xffff_ffff, b) ?? syntax.find(history & 0xffff, b)
            func adjustment(_ term: InitialsRanker.Entry) -> Double {
                let (frequency, pos, boundary) = evidence(term.key, tags, history, length, b)
                let domain = written * (boundary + frequency - Double(term.frequency))
                let prior = -0.10 * Double(term.prior) + 0.15 * Double(term.lift)
                let linkage = -0.40 * Double(term.cue) + 0.45 * Double(term.link)
                return 0.35 * (domain + 0.75 * pos + prior + linkage)
            }
            // A neural promotion can leave the second item with the highest
            // raw score. Require new evidence before reversing such a choice.
            let base = max(row[0].score, row[1].score)
            var best = base + adjustment(row[0]) + 0.65
            var winner = 0
            for i in 1..<min(5, row.count) {
                if base - row[i].score > 4 { break }
                let score = row[i].score + adjustment(row[i])
                if score > best { winner = i; best = score }
            }
            return winner
        }
        if winner != 0 { row.insert(row.remove(at: winner), at: 0) }
    }

    /// Select the first item from the established top five. Separately
    /// compete for the remaining eight positions from up to sixteen readings.
    func refine(_ row: inout [InitialsRanker.Entry], after context: String, history: UInt64, length: Int,
                expert: ExpertRanker? = nil) {
        guard row.count > 1 else { return }
        guard let lexical, let topics, history >> 48 != 0, (2...4).contains(length),
              row.count <= Self.reserve, row[0].cue < 6.5 else {
            if row.count > 9 { row.removeLast(row.count - 9) }
            return
        }
        file.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            var bias = 0, count = 0
            var triggers = SIMD16<UInt64>.zero
            var last: UInt64 = 0
            for scalar in context.unicodeScalars.suffix(12).reversed() {
                guard (0x4e00...0x9fff).contains(scalar.value) else { break }
                bias += Int(Int8(bitPattern: b[16 + Int(scalar.value)]))
                if length == 2, last != 0 {
                    let trigger = (UInt64(scalar.value) << 48) | (last << 32)
                    if !any(triggers .== trigger) {
                        triggers[count] = trigger
                        count += 1
                    }
                }
                last = UInt64(scalar.value)
            }
            let style = min(1, max(-1, 0.26 + Double(bias) / 224))
            let tags = syntax.find(history & 0xffff_ffff, b) ?? syntax.find(history & 0xffff, b)
            let extra = expert?.adjustments(row, after: context, history: history, length: length) ?? .zero
            let base = max(row[0].score, row[1].score)
            var best = -Double.infinity, winner = 0
            var order = SIMD16<Double>.zero
            for i in row.indices {
                let term = row[i]
                let (frequency, pos, boundary) = evidence(term.key, tags, history, length, b)
                // Smoothed priors when neither training stream contains this term.
                var regular = -0.63561, slope = 0.08969
                if let at = lexical.find(term.key, b) {
                    regular = Double(Int8(bitPattern: b[at])) / 32
                    slope = Double(Int8(bitPattern: b[at + 1])) / 128
                }
                var sum = 0
                for j in 0..<count {
                    if let at = topics.find(triggers[j] | term.key, b) { sum += Int(b[at]) }
                }
                let association = min(8, Double(sum) / 32)
                let lift = Double(term.lift), freq = Double(term.frequency)
                let cue = Double(term.cue), link = Double(term.link)
                let generic = 0.20 * frequency - 0.18 * Double(term.prior) - 0.16 * lift
                    - 0.10 * max(-2, min(8, Double(term.crossing))) + 0.10 * pos + 0.08 * boundary
                let domain = style * (slope + 0.06 * (frequency - freq) - 0.022 * freq + 0.025 * lift)
                let score = (i == 0 ? base : term.score) + generic + domain + regular
                order[i] = score + 0.22 * association + 0.05 * link - 0.06 * cue + 0.14 * Double(extra[i])
                if i < 5, i == 0 || base - term.score <= 4 {
                    let head = score + 0.45 * association - 0.32 * cue - 0.13 * link + 0.20 * Double(extra[i])
                        + (i == 0 ? 0.20 : 0)
                    if head > best { best = head; winner = i }
                }
            }
            // Stable insertion sort over the bounded list, with one protected winner.
            order[winner] = .infinity
            for i in 1..<row.count {
                let score = order[i]
                guard score > order[i - 1] else { continue }
                let entry = row[i]
                var j = i
                repeat {
                    row[j] = row[j - 1]
                    order[j] = order[j - 1]
                    j -= 1
                } while j > 0 && score > order[j - 1]
                row[j] = entry
                order[j] = score
            }
            if row.count > 9 { row.removeLast(row.count - 9) }
        }
    }
}
