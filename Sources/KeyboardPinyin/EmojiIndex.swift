import Foundation
import KeyboardCore

/// The sorted Unicode repertoire and trained lookup tables are read-only.
/// Each slot points at an exact UTF-8 key, a promotion budget and ranked
/// (glyph ID, weight) pairs. Never split a sequence into individual scalars.
struct EmojiIndex: Sendable {
    static let shared: EmojiIndex? = {
        // The signed IME carries a flat resource. SwiftPM supplies a bundle
        // for tests and for the standalone command line tools.
        let main = Bundle.main
        if let url = main.url(forResource: "emoji", withExtension: "kbi") {
            return try? EmojiIndex(url: url)
        }
        // The generated Bundle.module accessor traps when a standalone
        // benchmark is copied without its resources. Fail closed instead.
        for directory in [main.resourceURL, Bundle(for: PinyinEngine.self).resourceURL, main.bundleURL].compactMap({ $0 }) {
            let url = directory.appending(path: "keyboard_KeyboardPinyin.bundle")
            if let file = Bundle(url: url)?.url(forResource: "emoji", withExtension: "kbi") {
                return try? EmojiIndex(url: file)
            }
        }
        return nil
    }()

    private let file: Data
    private let mask: Int
    private let records: Int
    let glyphs: [String]
    private let ids: [String: Int]
    private let names: [String]

    func name(of glyph: String) -> String? { ids[glyph].map { names[$0] } }

    init(url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 16, data.prefix(4).elementsEqual("EMJ1".utf8) else { throw Lexicon.Failure.corruptIndex }
        let (slots, count, size) = data.withUnsafeBytes { b in
            (b.emojiOffset(4), b.emojiOffset(8), b.emojiOffset(12))
        }
        var cursor = 16 + slots * 4
        guard size == data.count, slots.nonzeroBitCount == 1, cursor < size,
              (1...65535).contains(count) else { throw Lexicon.Failure.corruptIndex }
        var glyphs: [String] = []
        var names: [String] = []
        var ids: [String: Int] = [:]
        names.reserveCapacity(count)
        glyphs.reserveCapacity(count)
        ids.reserveCapacity(count)
        func field() throws -> String {
            guard cursor < size else { throw Lexicon.Failure.corruptIndex }
            let length = Int(data[cursor])
            cursor += 1
            guard length > 0, cursor + length <= size,
                  let value = String(bytes: data[cursor..<(cursor + length)], encoding: .utf8)
            else { throw Lexicon.Failure.corruptIndex }
            cursor += length
            return value
        }
        for i in 0..<count {
            let glyph = try field()
            guard ids.updateValue(i, forKey: glyph) == nil else { throw Lexicon.Failure.corruptIndex }
            glyphs.append(glyph)
            names.append(try field())
        }
        self.names = names
        self.file = data
        self.mask = slots - 1
        self.records = cursor
        self.glyphs = glyphs
        self.ids = ids
    }

    private struct Hit {
        let policy: Int
        let indices: [Int]
        var budget: Int { min(policy & 3, 2) }
        var curated: Bool { policy & 4 != 0 }
        var literal: Bool { policy & 8 != 0 }
    }

    @discardableResult
    private func lookup(_ key: String, limit: Int, visit: (Int, Int) -> Void) -> Int {
        let length = key.utf8.count
        guard (1...255).contains(length) else { return 0 }
        return file.withUnsafeBytes { b in
            var slot = Int(truncatingIfNeeded: key.utf8.reduce(Lexicon.seed, Lexicon.step)) & mask
            for _ in 0...mask {
                let offset = b.emojiOffset(16 + slot * 4)
                guard offset >= records, offset + 3 <= b.count else { return 0 }
                let end = offset + 3 + length
                if b[offset] == length, end <= b.count, b[(offset + 3)..<end].elementsEqual(key.utf8) {
                    let count = min(limit, Int(b[offset + 2]))
                    guard end + count * 3 <= b.count else { return 0 }
                    for i in 0..<count {
                        let p = end + i * 3
                        let id = Int(b[p]) | Int(b[p + 1]) << 8
                        if id < glyphs.count { visit(id, Int(b[p + 2])) }
                    }
                    return Int(b[offset + 1])
                }
                slot = (slot + 1) & mask
            }
            return 0
        }
    }

    private func hit(_ key: String, limit: Int = 2) -> Hit? {
        var ids: [Int] = []
        let policy = lookup(key, limit: limit) { id, _ in ids.append(id) }
        return ids.isEmpty ? nil : Hit(policy: policy, indices: ids)
    }

    /// Score distinct character and bigram features, so a repeated filler
    /// cannot multiply its own evidence. Weak matches stay in the Emoji tab.
    private func classify(_ text: String, explicit: Bool) -> [Int] {
        let tail = text.suffix(12)
        let length = tail.count
        guard length >= (explicit ? 1 : 3) else { return [] }
        if !explicit {
            if tail.hasSuffix("怎么样") || tail.hasSuffix("为什么") || tail.hasSuffix("怎么办") { return [] }
            // A qualifying label must explain a recent bigram. Test that
            // necessary condition before allocating the score accumulator.
            let last = tail.suffix(3)
            var supported = false
            for pair in [last.suffix(2), last.prefix(2)] {
                lookup("~" + pair, limit: 1) { _, _ in supported = true }
                if supported { break }
            }
            if !supported { return [] }
        }
        var seen = Set<String>()
        var scores: [Int: (points: Int, features: Int, pair: Bool)] = [:]
        var previous: Character?
        for (index, c) in tail.enumerated() {
            func score(_ key: String, pair: Bool) {
                guard seen.insert(key).inserted else { return }
                lookup(key, limit: 8) { id, weight in
                    var item = scores[id] ?? (0, 0, false)
                    item.points += weight
                    item.features += 1
                    item.pair = item.pair || (pair && index >= length - 2)
                    scores[id] = item
                }
            }
            score("~" + String(c), pair: false)
            if let previous { score("~" + String(previous) + String(c), pair: true) }
            previous = c
        }
        return scores.compactMap { id, score -> (Int, Int)? in
            guard explicit || (score.points >= 105 && score.features >= 3 && score.pair) else { return nil }
            return (id, score.points)
        }.sorted { ($0.1, -$0.0) > ($1.1, -$1.0) }.prefix(explicit ? 10 : 1).map(\.0)
    }

    /// Search the most recent clause, including phrases split across two
    /// commits. A blocked positive match must also veto its pinyin fallback.
    private static let negatives = [
        "不", "没", "无", "别", "没有", "没法", "不要", "不会", "不准", "不算", "不该", "不需要",
        "不太", "不是很", "不怎么", "没那么", "一点也不"
    ]
    private func intent(_ text: String, after context: String = "") -> Hit? {
        if context.isEmpty, let exact = hit(text), exact.budget > 0 || exact.curated { return exact }
        if context.isEmpty && text.utf8.count <= 6 { return nil }
        let tail = String((context.suffix(8) + text).suffix(12))
        var part = tail[...]
        while let last = part.last, "啊呀呢吧啦哦哇噢了嘛哟吗".contains(last), part.count > 2 {
            part.removeLast()
        }
        if part.count >= 4, part.hasSuffix("一点") || part.hasSuffix("一下") {
            part = part.dropLast(2)
        }
        let minimum = context.isEmpty || text.utf8.count >= 6 ? 2 : 1
        let alreadyChecked = context.isEmpty && part.utf8.count == text.utf8.count
        let longest = min(9, part.count - (alreadyChecked ? 1 : 0))
        for length in stride(from: longest, through: minimum, by: -1) {
            let key = part.suffix(length)
            guard let h = hit(String(key)), h.budget > 0 else { continue }
            let prefix = part[..<key.startIndex]
            if !prefix.isEmpty, !prefix.hasSuffix("特别"), !prefix.hasSuffix("分别"),
               Self.negatives.contains(where: { prefix.hasSuffix($0) }) {
                return hit("不" + key) ?? Hit(policy: 0, indices: [])
            }
            return h
        }
        let guesses = classify(text, explicit: false)
        return guesses.isEmpty ? nil : Hit(policy: 1, indices: guesses)
    }

    func predictions(after text: String) -> [String] {
        let tail = text.suffix(12)
        let start = tail.lastIndex { $0.unicodeScalars.first?.properties.isIdeographic != true }
            .map { tail.index(after: $0) } ?? tail.startIndex
        guard start < tail.endIndex, let h = intent(String(tail[start...])) else { return [] }
        return h.indices.prefix(h.budget).map { glyphs[$0] }
    }

    /// Keep all presentation-only symbols outside the spelling lattice and
    /// personalization model. Promote at most two; never change candidate 1.
    func suggestions(for top: Candidate, key: String, consumed: Int, after context: String,
                     match: Conversion.Match) -> [String] {
        let direct = match == .preferred ? nil : hit(key)
        var chosen: Hit?
        // An explicit chat abbreviation (omg, xswl) is better evidence than
        // the suffix of a speculative phonetic sentence. Still allow real
        // context to override it, e.g. 不 followed by kaixin.
        if let direct, direct.budget > 0, direct.literal || (context.isEmpty && direct.curated) {
            chosen = direct
        } else if top.consumed == consumed, match != .partial, match != .literalPrefix,
                  top.text.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }) {
            chosen = intent(top.text, after: context)
        }
        if chosen == nil, let direct, direct.budget > 0 { chosen = direct }
        guard let chosen else { return [] }
        return chosen.indices.prefix(chosen.budget).map { glyphs[$0] }
    }

    /// Return a stable, duplicate-free permutation, including components and
    /// newly standardized sequences even if the OS has no single glyph yet.
    func browse(_ conversion: Conversion) -> [Candidate] {
        let raw = conversion.markedText.filter { $0 != " " }
        let length = raw.count
        guard length > 0 else { return [] }
        let query = raw.lowercased().filter { $0.isLetter || $0.isNumber }
        let key = String(decoding: PinyinSpelling.lookupKey(Array(query.utf8)), as: UTF8.self)
        var seen = [Bool](repeating: false, count: glyphs.count)
        var ordered: [Candidate] = []
        ordered.reserveCapacity(glyphs.count)
        func append(_ id: Int) {
            guard !seen[id] else { return }
            seen[id] = true
            ordered.append(Candidate(glyphs[id], consumed: length, isSupplementary: true))
        }
        func matches(_ word: String, _ count: Int) {
            lookup(word, limit: count) { id, _ in append(id) }
        }
        let words = conversion.candidates.prefix(16).filter { $0.consumed == length }
        for word in words.prefix(3) where word.isSupplementary {
            if let i = ids[word.text] { append(i) }
        }
        if let head = words.first { matches(head.text, 2) }
        matches(key, 10)
        for word in words.dropFirst() { matches(word.text, 2) }
        if let head = words.first {
            classify(head.text, explicit: true).forEach(append)
            matches(head.text, 32)
        }
        matches(key, 32)
        if key.utf8.count >= 2 { matches("^" + key.prefix(12), 12) }
        if ordered.isEmpty {
            for c in "😂🤣😊🥹😍👍🙏❤️🎉🔥🤔😅" {
                if let i = ids[String(c)] { append(i) }
            }
        }
        for id in glyphs.indices { append(id) }
        return ordered
    }
}

private extension UnsafeRawBufferPointer {
    func emojiOffset(_ index: Int) -> Int {
        Int(UInt32(littleEndian: loadUnaligned(fromByteOffset: index, as: UInt32.self)))
    }
}
