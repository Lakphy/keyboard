import Foundation
import KeyboardCore
import Synchronization

/// Supplemental character data. Sorting or filtering never changes the amount
/// of raw input consumed by a candidate, including partially converted words.
public struct CharacterCatalog: Sendable {
    private typealias Scalar = Unicode.Scalar

    private struct Reading: Sendable {
        let text: String
        let code: String
        let tone: Int

        init(_ text: String) {
            self.text = text
            var code = ""
            var tone = 0
            for scalar in text.decomposedStringWithCanonicalMapping.unicodeScalars {
                switch scalar.value {
                case 0x304: tone = 1
                case 0x301: tone = 2
                case 0x30c: tone = 3
                case 0x300: tone = 4
                case 0x308 where code.last == "u": code.removeLast(); code.append("v")
                case 97...122: code.unicodeScalars.append(scalar)
                default: break
                }
            }
            self.code = code
            self.tone = tone
        }
    }

    private struct Entry: Sendable {
        let radical: UInt8
        let strokes: UInt8
        let tone: UInt8
        let ids: String?
        let readings: [Reading]
    }

    private enum Failure: Error {
        case invalidRow(Int), emptyCatalog
    }

    private let entries: [Unicode.Scalar: Entry]
    private final class ReverseLookup: Sendable {
        let state = Mutex<StructureIndex?>(nil)
    }
    private let reverse = ReverseLookup()

    public init(url: URL) throws {
        let data = try String(contentsOf: url, encoding: .utf8)
        var entries: [Unicode.Scalar: Entry] = [:]
        entries.reserveCapacity(data.utf8.count / 28)
        // The six columns use ASCII field delimiters. Scan bytes instead of
        // segmenting every Chinese character and accent into grapheme clusters.
        // Most entries share a pronunciation list. Intern the complete lists.
        var readings: [String: [Reading]] = [:]
        let bytes = Array(data.utf8)
        var fields = [Range<Int>](repeating: 0..<0, count: 6)
        var line = 0
        var column = 0
        var start = 0
        for offset in 0...bytes.count {
            let byte = offset == bytes.count ? 10 : bytes[offset]
            guard byte == 9 || byte == 10 || byte == 13 else { continue }
            guard column < fields.count else { throw Failure.invalidRow(line + 1) }
            fields[column] = start..<offset
            start = offset + 1
            if byte == 9 { column += 1; continue }
            if column == 0 && fields[0].isEmpty { continue }
            line += 1
            func field(_ index: Int) -> String { String(decoding: bytes[fields[index]], as: UTF8.self) }
            guard column >= 4, let scalar = Unicode.Scalar(field(0)),
                  scalar.properties.isIdeographic, entries[scalar] == nil,
                  let radical = UInt8(field(1)), (1...214).contains(radical),
                  let strokes = UInt8(field(2)), strokes > 0,
                  let tone = UInt8(field(3)), tone <= 4
            else { throw Failure.invalidRow(line) }
            let key = column == 5 ? field(5) : ""
            let list: [Reading]
            if let existing = readings[key] {
                list = existing
            } else {
                list = key.split(separator: ",").map { Reading(String($0)) }
                readings[key] = list
            }
            entries[scalar] = Entry(radical: radical, strokes: strokes, tone: tone,
                                    ids: fields[4].isEmpty ? nil : field(4), readings: list)
            column = 0
        }
        guard !entries.isEmpty else { throw Failure.emptyCatalog }
        self.entries = entries
    }

    private func singleCharacter(_ text: String) -> Entry? {
        guard let scalar = text.unicodeScalars.first, text.unicodeScalars.dropFirst().isEmpty else { return nil }
        return entries[scalar]
    }

    public func structure(of text: String) -> String? {
        singleCharacter(text)?.ids
    }

    public func readings(of text: String) -> String? {
        guard let readings = singleCharacter(text)?.readings, !readings.isEmpty else { return nil }
        return readings.map(\.text).joined(separator: ", ")
    }

    // A dictionary radical number can have several written forms. Prefer the
    // form present in the decomposition, then the normal simplified variant.
    private static let variants: [UInt8: String] = [
        9: "亻", 18: "刂", 26: "㔾", 61: "忄⺗", 63: "户", 64: "扌", 66: "攵",
        85: "氵氺", 86: "灬", 93: "牜", 94: "犭", 96: "王", 113: "礻", 118: "⺮",
        120: "纟糹", 122: "罒", 130: "月", 140: "艹", 145: "衤", 147: "见", 149: "讠",
        154: "贝", 157: "𧾷", 159: "车", 162: "辶", 163: "阝", 167: "钅釒",
        168: "长", 169: "门", 170: "阝", 178: "韦", 181: "页", 182: "风", 183: "飞",
        184: "饣飠", 187: "马", 195: "鱼", 196: "鸟", 197: "卤", 199: "麦", 201: "黄",
        205: "黾", 210: "齐", 211: "齿", 212: "龙", 213: "龟"
    ]

    public func displayGroupLabel(for text: String, category: CandidateCategory) -> String? {
        guard let first = text.unicodeScalars.first, let entry = entries[first] else { return nil }
        if category == .radical, let forms = Self.variants[entry.radical] {
            for form in forms.unicodeScalars where first == form || entry.ids?.unicodeScalars.contains(form) == true {
                return String(form)
            }
        }
        return groupLabel(for: String(first), category: category)
    }

    public func refined(_ words: [Candidate], by category: CandidateCategory, spelling: String) -> [Candidate] {
        switch category {
        case .frequency, .emoji: return sorted(words, by: category)
        case .structure: return decompose(spelling, words: words)
        case .radical, .strokes:
            let keyed = words.compactMap { word -> (Candidate, Int, String)? in
                guard let first = word.text.unicodeScalars.first, let entry = entries[first] else { return nil }
                if category == .strokes { return (word, Int(entry.strokes), "") }
                return (word, Int(entry.radical), displayGroupLabel(for: word.text, category: .radical) ?? "")
            }
            return keyed.sorted { ($0.1, $0.2) < ($1.1, $1.2) }.map(\.0)
        }
    }

    /// Build only the component-to-ideograph adjacency list, once on first
    /// use of the structure panel. A search visits only characters starting
    /// with a matching component, without enumerating polyphonic combinations.
    private struct StructureIndex: Sendable {
        private var uses = [Scalar: Int]()
        private var startingWith = [Scalar: [Scalar]]()
        private var components = [String: [Scalar]]()
        private var matches = [String: [Scalar]]()
        private var longestCode = 0

        private static func isLeaf(_ char: Scalar) -> Bool {
            !(0x2ff0...0x2fff).contains(char.value)
        }

        init(entries: [Scalar: Entry]) {
            for (scalar, entry) in entries {
                guard let ids = entry.ids else { continue }
                var leaves = ids.unicodeScalars.lazy.filter(Self.isLeaf).makeIterator()
                guard let first = leaves.next(), let second = leaves.next() else { continue }
                startingWith[first, default: []].append(scalar)
                uses[first, default: 0] += 1
                uses[second, default: 0] += 1
                while let next = leaves.next() { uses[next, default: 0] += 1 }
            }
            let basics = "一二三十人口手足心目耳鼻舌日月山水火木石田土金禾食衣车马鱼鸟虫牛羊犬女子大小上下左右中".unicodeScalars
            let priority = Dictionary(uniqueKeysWithValues: basics.enumerated().map { ($1, $0) })
            for scalar in Set(uses.keys).union(basics) {
                guard let entry = entries[scalar] else { continue }
                for reading in entry.readings where !reading.code.isEmpty {
                    let code = reading.code
                    if components[code]?.last != scalar {
                        components[code, default: []].append(scalar)
                        longestCode = max(longestCode, code.utf8.count)
                    }
                }
            }
            for key in components.keys {
                components[key]?.sort {
                    (priority[$0] ?? .max, -(uses[$0] ?? 0), $0.value) <
                    (priority[$1] ?? .max, -(uses[$1] ?? 0), $1.value)
                }
            }
        }

        /// A lower cost denotes fewer alternate pronunciations. Only descend
        /// into a syllable if its spelling matches the remaining input.
        private func cost(_ code: Substring, _ leaves: ArraySlice<Scalar>,
                          entries: [Scalar: Entry]) -> Int? {
            guard let part = leaves.first else { return code.isEmpty ? 0 : nil }
            guard !code.isEmpty, let pronunciations = entries[part]?.readings else { return nil }
            var best: Int?
            for reading in pronunciations where !reading.code.isEmpty && code.hasPrefix(reading.code) {
                let tail = code.dropFirst(reading.code.utf8.count)
                guard let next = cost(tail, leaves.dropFirst(), entries: entries) else { continue }
                let rank = next + (reading.code == pronunciations[0].code ? 0 : 1)
                if rank == 0 { return 0 }
                best = min(best ?? .max, rank)
            }
            return best
        }

        mutating func lookup(_ key: String, entries: [Scalar: Entry]) -> [Scalar] {
            if let cached = matches[key] { return cached }
            var hits: [(scalar: Scalar, alternate: Int, popularity: Int)] = []
            for end in 1..<min(longestCode + 1, key.count) {
                let prefix = String(key.prefix(end))
                guard let initials = components[prefix] else { continue }
                for first in initials {
                    guard let choices = startingWith[first] else { continue }
                    for scalar in choices {
                        guard let ids = entries[scalar]?.ids else { continue }
                        let leaves = Array(ids.unicodeScalars.filter(Self.isLeaf))
                        guard let rank = cost(key[...], leaves[...], entries: entries) else { continue }
                        let popularity = leaves.reduce(0) { $0 + (uses[$1] ?? 0) }
                        hits.append((scalar, rank, popularity))
                    }
                }
            }
            hits.sort {
                ($0.alternate, -$0.popularity, $0.scalar.value) <
                ($1.alternate, -$1.popularity, $1.scalar.value)
            }
            var found = Set<Scalar>()
            let results = hits.map(\.scalar).filter { found.insert($0).inserted }
            // Cache successful dictionary codes only. Never retain arbitrary
            // composition text, and keep the cache size independent of usage.
            if !results.isEmpty {
                if matches.count >= 256 { matches.removeAll(keepingCapacity: true) }
                matches[key] = results
            }
            return results
        }

        func single(_ key: String) -> [Scalar] { components[key] ?? [] }
    }

    /// Safe to prewarm off the main thread on the first panel expansion.
    /// Concurrent structure queries use the same lock and never see a partial index.
    public func prepareStructures() {
        reverse.state.withLock { state in
            if state == nil { state = StructureIndex(entries: entries) }
        }
    }

    private func decompose(_ spelling: String, words: [Candidate]) -> [Candidate] {
        // Spaces are generated by the segmenter. Typed apostrophes belong
        // to the previous segment's consumed range, even at the very end.
        var boundaries: [(key: String, consumed: Int)] = []
        var key = ""
        var consumed = 0
        let lookup = PinyinSpelling.lookupKey(Array(spelling.utf8))
        for c in String(decoding: lookup, as: UTF8.self) {
            if c == " " || c == "'" {
                if c == "'" { consumed += 1 }
                if !key.isEmpty { boundaries.append((key, consumed)) }
            } else {
                key.append(c == "ü" ? "v" : c)
                consumed += 1
            }
        }
        guard !key.isEmpty else { return [] }
        if boundaries.last?.key != key { boundaries.append((key, consumed)) }
        let (results, offset) = reverse.state.withLock { state -> ([Scalar], Int?) in
            if state == nil { state = StructureIndex(entries: entries) }
            for part in boundaries.reversed() {
                let matches = state!.lookup(part.key, entries: entries)
                if !matches.isEmpty { return (matches, part.consumed) }
            }
            return (boundaries.count == 1 ? state!.single(key) : [], nil)
        }
        return results.map { scalar in
            let text = String(scalar)
            if let offset { return Candidate(text, consumed: offset) }
            return words.first { $0.text == text } ?? Candidate(text, consumed: consumed)
        }
    }

    public func groupLabel(for text: String, category: CandidateCategory) -> String? {
        guard let entry = singleCharacter(text) else { return nil }
        switch category {
        case .radical:
            // U+2F00...U+2FD5 are Kangxi radicals in dictionary order. NFKC
            // maps the compatibility symbol to its ordinary ideograph.
            guard let radical = Unicode.Scalar(0x2f00 + Int(entry.radical) - 1) else { return nil }
            return String(radical).precomposedStringWithCompatibilityMapping
        case .strokes: return String(entry.strokes)
        case .structure: return entry.ids?.first.map(String.init)
        case .emoji, .frequency: return nil
        }
    }

    public func sorted(_ words: [Candidate], by category: CandidateCategory) -> [Candidate] {
        switch category {
        case .frequency: return words
        case .emoji:
            return words.filter { !$0.text.isEmpty && $0.text.allSatisfy(Self.isEmoji) }
        case .radical, .strokes, .structure: break
        }

        // Compute each key once. Stable sorting preserves frequency inside a
        // group, and keeps unclassified phrases in their original order below it.
        func key(_ word: Candidate) -> Int {
            guard let entry = singleCharacter(word.text) else { return .max }
            switch category {
            case .radical: return Int(entry.radical) * 256 + Int(entry.strokes)
            case .strokes: return Int(entry.strokes)
            case .structure:
                guard let root = entry.ids?.unicodeScalars.first else { return .max }
                return Int(root.value)
            case .frequency, .emoji: return .max
            }
        }
        return words.map { ($0, key($0)) }.sorted { $0.1 < $1.1 }.map(\.0)
    }

    public static func isEmoji(_ character: Character) -> Bool {
        let scalars = character.unicodeScalars
        guard let base = scalars.first, base.properties.isEmoji, !scalars.contains("\u{fe0e}") else { return false }
        // A bare number or '#' can be part of a keycap but is not itself emoji.
        return base.properties.isEmojiPresentation || scalars.contains("\u{fe0f}") || scalars.contains("\u{20e3}")
            || (base.properties.isEmojiModifierBase && scalars.contains { $0.properties.isEmojiModifier })
    }

    public func filtered(_ words: [Candidate], tone: Int, spelling: String = "") -> [Candidate] {
        guard (1...4).contains(tone) else { return words }
        guard PinyinSpelling.allowsTone(spelling) else { return [] }
        var syllable = String(spelling.prefix { $0 != " " && $0 != "'" }).replacingOccurrences(of: "ü", with: "v")
        if syllable == "lue" { syllable = "lve" }
        return words.filter { word in
            guard let first = word.text.unicodeScalars.first(where: { $0.properties.isIdeographic }),
                  let entry = entries[first] else { return false }
            if syllable.isEmpty || entry.readings.isEmpty { return entry.tone == UInt8(tone) }
            let complete = entry.readings.contains { $0.code == syllable }
            return entry.readings.contains {
                $0.tone == tone && (complete ? $0.code == syllable : $0.code.hasPrefix(syllable))
            }
        }
    }

    private static let marks = ["\u{0304}", "\u{0301}", "\u{030c}", "\u{0300}"]

    /// Mark the first unconfirmed syllable, leaving subsequent syllables alone.
    /// Prefer a/e/o over a medial; iu and ui carry the tone on the last vowel.
    public func markedText(_ display: String, tone: Int) -> String {
        guard (1...4).contains(tone), PinyinSpelling.allowsTone(display) else { return display }
        var letters = Array(display)
        func isVowel(_ letter: Character) -> Bool { "aeiouüvAEIOUÜV".contains(letter) }
        let syllable = letters.prefix { ($0.isASCII && $0.isLetter) || $0 == "ü" || $0 == "Ü" }
        guard let first = syllable.firstIndex(where: isVowel) else { return display }
        let vowels = syllable[first...].prefix(while: isVowel)
        let target = vowels.firstIndex { "aeoAEO".contains($0) } ?? (vowels.endIndex - 1)
        for i in vowels.indices {
            if letters[i] == "v" { letters[i] = "ü" }
            if letters[i] == "V" { letters[i] = "Ü" }
        }
        let marked = String(letters[target]) + Self.marks[tone - 1]
        letters[target] = Character(marked.precomposedStringWithCanonicalMapping)
        return String(letters)
    }
}
