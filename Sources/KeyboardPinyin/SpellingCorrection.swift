import Foundation
import KeyboardCore

/// A radius-one symmetric deletion index. A dropped letter matches the
/// input directly. For substitutions and transpositions the input also
/// drops one letter, then we verify the positions and keyboard geometry.
/// Extra letters use the existing exact dictionary. Never run a second
/// sentence decoder or enumerate an alphabet's worth of insertions.
extension Lexicon {
    static let deletionPrefix: UInt8 = 4
    static let correctionLength = 4...19
    static let correctionFloor: UInt32 = 80

    static func indexDeletions(_ spelling: String, text: String, frequency: UInt32,
                               groups: inout [String: [Word]]) {
        let bytes = Array(spelling.utf8)
        guard correctionLength.contains(bytes.count) else { return }
        var i = 0
        while i < bytes.count {
            let letter = bytes[i]
            var positions: UInt64 = 0
            // Repeated letters share a deletion key. Keep all valid positions.
            var key = bytes
            key.remove(at: i)
            key.insert(deletionPrefix, at: 0)
            repeat {
                positions |= 1 << i
                i += 1
            } while i < bytes.count && bytes[i] == letter
            // This private namespace stores the missing key byte and its
            // possible positions in place of the regular syllable mask.
            let record = Word(text: text, frequency: frequency, boundaries: positions << 8 | UInt64(letter),
                              match: .exact)
            groups[String(decoding: key, as: UTF8.self), default: []].append(record)
        }
    }

    private static let neighbors: [UInt32] = {
        var keys: [(Int, Int, Int)] = []
        for (row, shift) in [("qwertyuiop", 0), ("asdfghjkl", 1), ("zxcvbnm", 3)] {
            for (column, byte) in row.utf8.enumerated() {
                keys.append((Int(byte) - 97, column * 4 + shift, shift == 0 ? 0 : shift == 1 ? 4 : 8))
            }
        }
        var adjacent = Array(repeating: UInt32(0), count: 26)
        for (a, x, y) in keys {
            for (b, u, v) in keys where a != b && (x-u)*(x-u) + (y-v)*(y-v) <= 25 {
                adjacent[a] |= 1 << b
            }
        }
        return adjacent
    }()

    private static func adjacent(_ a: UInt8, _ b: UInt8) -> Bool {
        guard (97...122).contains(a), (97...122).contains(b) else { return false }
        return neighbors[Int(a) - 97] & (1 << (b - 97)) != 0
    }

    struct Correction {
        enum Edit { case swap, repeated, extra, neighbor, missing }
        let text: String
        let edit: Edit
        let score: Double
        let frequency: UInt32
        // Position of a neighboring extra key, omission or transposition, relative
        // to the beginning of the current span.
        var offset: Int?

        /// A deleted letter can leave a sequence of individually valid
        /// syllables. Compare their joint likelihood, not just the lift:
        /// common conversational pairs can have low lift but high priors.
        func repairsOmission(against reading: Candidate?, complete: Bool, literal: Bool,
                             history: UInt64, model: AssociationModel?) -> Bool {
            guard edit == .missing, frequency >= 500 else { return false }
            // A bare initial i or u can be literal text. Only a missing
            // first key can account for it, never an edit farther inside.
            if literal { return offset == 0 && score >= 5 }
            guard complete else { return true }
            guard let model, let reading, (6...12).contains(reading.text.utf8.count),
                  reading.text.utf8.count == text.utf8.count,
                  reading.text.unicodeScalars.allSatisfy({ (0x4e00...0x9fff).contains($0.value) }) else { return false }
            let length = text.utf8.count / 3
            func likelihood(_ word: String) -> Double {
                let key = AssociationModel.history(word)
                return model.prior(key, length: length) + model.gain(history: history, next: key, length: length)
            }
            let original = likelihood(reading.text)
            guard original < Double(length) else { return false }
            // Demand a much wider lead once the literal phrase has
            // above-background probability in the conversation model.
            return likelihood(text) - original >= (original < 0 ? 2 : 6)
        }

        func competes(with alias: Word) -> Bool {
            guard edit == .extra, let offset, alias.match == .short,
                  alias.text.utf8.count == text.utf8.count + 3 else { return false }
            // Adjacent syllable starts identify an isolated initial. Never
            // delete the last initial of a word the user is still spelling.
            return alias.boundaries >> offset & 3 == 3
        }

        func supported(over alias: Word, history: UInt64, model: AssociationModel?) -> Bool {
            // A common alias such as 短视频 has stronger spelling evidence
            // than dropping the leading d to form 视频.
            guard let model, history > 65535, alias.frequency < 1_000,
                  frequency >= max(500, 4 * alias.frequency), score >= 8,
                  alias.text.utf8.count <= 12,
                  alias.text.unicodeScalars.allSatisfy({ (0x4e00...0x9fff).contains($0.value) }) else { return false }
            // Compare the gain *due to the committed prefix* so the longer
            // mixed reading does not win just by having an extra transition.
            func lift(_ term: String) -> Double {
                let key = AssociationModel.history(term)
                let length = term.utf8.count / 3
                return model.gain(history: history, next: key, length: length)
                    - model.gain(history: 0, next: key, length: length)
            }
            let gain = lift(text)
            let margin = gain - lift(alias.text)
            if gain >= 5 && margin >= 3.5 { return true }
            guard gain >= 2, margin >= 2 else { return false }
            return model.suggestions(history, limit: 6, curatedOnly: true).contains {
                $0.key > 65535 && $0.text == text
            }
        }
    }

    func corrections(_ keys: ArraySlice<UInt8>, history: UInt64, model: AssociationModel?,
                     omissionsOnly: Bool = false) -> [Correction] {
        let n = keys.count
        guard Self.correctionLength.contains(n) else { return [] }
        var hits: [Correction] = []
        func offer(_ word: Word, _ edit: Correction.Edit, _ weight: Double, offset: Int? = nil) {
            let bytes = word.text.utf8.count
            guard word.frequency >= Self.correctionFloor, bytes >= 6, bytes <= 18,
                  word.text.unicodeScalars.allSatisfy({ (0x4e00...0x9fff).contains($0.value) }) else { return }
            var score = log(Double(word.frequency)) + weight
            if let model, history != 0 {
                let length = min(bytes / 3, 4)
                let code = AssociationModel.history(bytes <= 12 ? word.text : String(word.text.prefix(4)))
                let gain = model.gain(history: history, next: code, length: length)
                    - model.gain(history: 0, next: code, length: length)
                score += max(-1.5, min(3, gain * 0.75))
            }
            let hit = Correction(text: word.text, edit: edit, score: score,
                                 frequency: word.frequency, offset: offset)
            if let index = hits.firstIndex(where: { $0.text == word.text }) {
                if hits[index].score < score { hits[index] = hit }
            } else { hits.append(hit) }
        }

        withLookup { lookup in
            var buffer: [UInt8] = [Self.deletionPrefix] + keys
            var options = [Word]()
            func probe(_ key: ArraySlice<UInt8>, limit: Int) {
                options.removeAll(keepingCapacity: true)
                _ = lookup(key, key.reduce(Self.seed, Self.step), 0, limit, true, false, &options)
            }
            probe(buffer[...], limit: 16)
            for word in options {
                let positions = word.boundaries >> 8
                // A missing final letter is normally a prefix still being typed.
                guard positions & ((1 << n) - 1) != 0 else { continue }
                offer(word, .missing, positions == 1 ? -1.3 : 0, offset: positions.trailingZeroBitCount)
            }
            // A short exact word needs at most one deletion-index probe.
            if omissionsOnly { return }
            // One-syllable words are intentionally absent from the fuzzy
            // index. The inverted nasal ending is unambiguous enough to
            // probe directly, without matching arbitrary single characters.
            if n <= 6 && keys.suffix(2).elementsEqual("gn".utf8) {
                buffer.swapAt(n - 1, n)
                probe(buffer.dropFirst(), limit: 3)
                for word in options where word.match == .exact && word.boundaries == 1
                        && word.frequency >= 2_000 && word.text.utf8.count == 3 {
                    hits.append(Correction(text: word.text, edit: .swap,
                                           score: log(Double(word.frequency)) + 2.3, frequency: word.frequency))
                }
                buffer.swapAt(n - 1, n)
            }
            // Removing one letter can expose any of the first four bytes
            // in the three-letter prefix. Only ordinary spelling probes are
            // covered by the optional length table, never the deletion index.
            let filter = keys.prefix(4).allSatisfy { (97...122).contains($0) } ? prefixes : nil
            let shorter: UInt64 = 1 << (n - 2)
            buffer.remove(at: 1)
            for i in 0..<n {
                if i > 0 { buffer[i] = keys[keys.startIndex + i - 1] }
                let c = keys[keys.startIndex + i]
                let bit: UInt64 = 1 << i
                probe(buffer[...], limit: 16)
                for word in options {
                    let positions = word.boundaries >> 8
                    let restored = UInt8(truncatingIfNeeded: word.boundaries)
                    if c == restored {
                        // The same byte was removed on both sides, at adjacent
                        // positions. Moving it further would take multiple edits.
                        if positions & bit == 0 && positions & ((bit << 1) | (bit >> 1)) != 0 {
                            offer(word, .swap, 2.3, offset: positions & (bit >> 1) != 0 ? i - 1 : i)
                        }
                    } else if positions & bit != 0 && Self.adjacent(c, restored) {
                        offer(word, .neighbor, i == 0 ? -0.7 : 0.2)
                    }
                }
                let left = i > 0 ? buffer[i] : 0
                let right = i + 1 < n ? buffer[i+1] : 0
                guard c != left else { continue }
                if let filter, filter.lengths(buffer, from: 1) & shorter == 0 { continue }
                probe(buffer.dropFirst(), limit: 4)
                for word in options where word.match == .exact && word.boundaries != 1 {
                    if c == right { offer(word, .repeated, 1.9) }
                    else {
                        let nearby = Self.adjacent(c, left) || Self.adjacent(c, right)
                        offer(word, .extra, (nearby ? 0.4 : -1.5) - (i == 0 || i == n-1 ? 0.8 : 0),
                              offset: nearby ? i : nil)
                    }
                }
            }
        }
        return hits.sorted { $0.score > $1.score }
    }
}
