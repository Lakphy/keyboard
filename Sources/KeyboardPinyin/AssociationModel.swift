import Foundation

/// Read-only KBL2 image. See Tools/Language/build.py for the inverse layout.
/// A Unicode scalar occupies 16 bits. The low end is the most recent Hanzi.
/// All values from the image are checked before using them as offsets.
public struct AssociationModel: Sendable {
    private let file: Data
    private let topics: TopicIndex?
    let initials: InitialsIndex?
    let links: WordLinkIndex?
    let written: WordLinkIndex?
    private let continuation: ContinuationIndex?
    private let shift: Int
    private let records: Int
    private let lists: Int
    public let count: Int
    public let contextCount: Int
    public var hasInitials: Bool { initials != nil }
    public var hasInitialsExpert: Bool { initials?.expert != nil }
    public var hasInitialsGrammar: Bool { initials?.grammar != nil }
    public var hasTopics: Bool { topics != nil }
    public var hasWrittenLinks: Bool { written != nil }
    public var hasWordLinks: Bool { links != nil }
    public var hasContinuations: Bool { continuation != nil }
    public enum Failure: Error { case corruptModel }

    public init(url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 32 else { throw Failure.corruptModel }
        let h = data.withUnsafeBytes { (b: UnsafeRawBufferPointer) in (0..<8).map { b.int32($0 * 4) } }
        guard h[0] == 0x324c424b, h[1] == data.count, (1...26).contains(h[2]),
              h[3] > 0, h[4] <= h[3], h[5] <= data.count else { throw Failure.corruptModel }
        shift = 64 - h[2]
        records = 32 + ((1 << h[2]) + 1) * 4
        count = h[3]
        contextCount = h[4]
        lists = h[5]
        guard lists == records + count * 13 else { throw Failure.corruptModel }
        file = data
        initials = try? InitialsIndex(url: url.deletingLastPathComponent().appending(path: "initials.kbr"))
        topics = try? TopicIndex(url: url.deletingLastPathComponent().appending(path: "topics.kbs"))
        links = try? WordLinkIndex(url: url.deletingLastPathComponent().appending(path: "links.kbt"))
        written = try? WordLinkIndex(url: url.deletingLastPathComponent().appending(path: "written.kbt"))
        continuation = try? ContinuationIndex(url: url.deletingLastPathComponent().appending(path: "next.kbw"))
    }

    // A measure phrase can separate the predicate and the word to be
    // predicted. Keep the literal suffix, and interpolate one shorter context.
    private static let intervening = Set("""
        一下 一些 一点 一种 一位 一个 一次 一趟 一封 一份 一本 一台 一部 一张 一杯 一瓶
        一间 一家 一首 一条 一套 一辆 一件 一场 一款 一段 一对 一批 几个 几份 这些 那些
        """.split(whereSeparator: \.isWhitespace).map { history(String($0)) })

    static func predicate(before history: UInt64, context: String) -> UInt64 {
        guard history > UInt32.max, intervening.contains(history & 0xffff_ffff) else { return 0 }
        return Self.history(String(context.unicodeScalars.suffix(6).dropLast(2)))
    }

    private func topicEvidence(_ context: String, initials: Bool) -> [UInt64: TopicIndex.Signal] {
        guard let topics else { return [:] }
        var result = topics.evidence(after: context, initials: initials)
        let predicate = Self.predicate(before: Self.history(context), context: context)
        if predicate != 0 {
            let earlier = String(context.unicodeScalars.suffix(12).dropLast(2))
            for (key, hit) in topics.evidence(after: earlier, initials: initials) where key > 65535 {
                result[key, default: TopicIndex.Signal()].adjacent += 0.65 * hit.adjacent
            }
            for (i, hint) in suggestions(predicate, limit: 8).enumerated()
                where hint.source >= 2 && (6...12).contains(hint.text.utf8.count) {
                let gain = (hint.source == 3 ? 0.19 : 0.09) / (1 + Double(i) * 0.25)
                result[Self.history(hint.text), default: TopicIndex.Signal()].adjacent += gain
            }
        }
        return result
    }

    func abbreviationEvidence(after context: String) -> [UInt64: Double] {
        var result = links?.evidence(after: context).mapValues { min(6.5, log1p(300 * $0)) } ?? [:]
        if let written {
            for (term, rate) in written.collocations(after: Self.history(context), allowPair: true) where rate >= 0.002 {
                let gain = log1p(400 * rate)
                result[term] = max(result[term] ?? 0, gain)
            }
        }
        for (term, hit) in topicEvidence(context, initials: true) where term > 65535 {
            let strength = 520 * hit.adjacent + 350 * hit.related
            if strength < 1.7 { continue }
            let gain = log1p(strength)
            let previous = result[term] ?? 0
            result[term] = min(7, max(previous, gain) + 0.3 * min(previous, gain))
        }
        return result
    }

    static func history(_ text: String) -> UInt64 {
        var result: UInt64 = 0
        for scalar in text.unicodeScalars.suffix(4) {
            result = (0x4e00..<0xa000).contains(scalar.value) ? (result << 16) | UInt64(scalar.value) : 0
        }
        return result
    }

    @inline(__always)
    private func position(_ key: UInt64, _ bytes: UnsafeRawBufferPointer) -> Int? {
        let slot = Int((key &* 0x9e3779b97f4a7c15) >> shift)
        let start = bytes.int32(32 + slot * 4)
        let end = bytes.int32(36 + slot * 4)
        guard start < end, end <= count, end - start <= 128 else { return nil }
        for i in start..<end {
            let p = records + i * 13
            if bytes.loadUnaligned(fromByteOffset: p, as: UInt64.self).littleEndian == key { return p }
        }
        return nil
    }

    // Natural log likelihoods are centered on a common background. All
    // complete paths with the same syllables share this additive constant.
    static let beginning: UInt64 = 0x3000
    static let ending: UInt64 = 0x3001

    func prior(_ word: UInt64, length: Int) -> Double {
        file.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var score = 0.0
            for i in 0..<length {
                let scalar = (word >> (16 * i)) & 65535
                if let p = position(scalar, bytes) {
                    score += Double(Int8(bitPattern: bytes[p + 8])) / 16
                } else { score -= 4.3 }
            }
            return score
        }
    }

    /// Back off to the longest observed suffix. Score all transitions,
    /// including those inside a phrase, so that an unusual dictionary word
    /// can lose to a much better-supported sequence of common words.
    func gain(history: UInt64, next: UInt64, length: Int) -> Double {
        guard next != 0 else { return 0 }
        return file.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var h = history
            var gain = 0.0
            for i in 0..<length {
                h = (h << 16) | ((next >> (16 * (length - i - 1))) & 65535)
                var key = h
                var score = -2.2
                while key > 65535 {
                    if let p = position(key, bytes) {
                        let q = Int8(bitPattern: bytes[p + 8])
                        if q != -128 {
                            score = max(-3.5, Double(q) / 16)
                            break
                        }
                    }
                    key &= UInt64.max >> (((key.leadingZeroBitCount >> 4) + 1) * 16)
                }
                gain += score
            }
            return gain
        }
    }

    struct Suggestion {
        var text: String
        var source: Int
        var key: UInt64
    }

    func predictionSignals(after context: String) -> [UInt64: TopicIndex.Signal] {
        topicEvidence(context, initials: false)
    }

    /// A two-character suffix alone often predicts a related term instead
    /// of a likely continuation. Require independent, non-adjacent topic
    /// evidence for the same whole word. Cap reinforcement for rare pairs.
    static func corroborate(_ scores: [UInt64: Double], in signals: inout [UInt64: TopicIndex.Signal]) {
        for (word, score) in scores where word > 65535 && score > 0.002 {
            guard let cue = signals[word], cue.related > 0 else { continue }
            signals[word]?.adjacent += 3 * min(0.10, score)
        }
    }

    /// Shared only for a single prediction call. Never retained in the
    /// read-only model or reused after the host changes its context.
    final class Evidence {
        var topics: [UInt64: TopicIndex.Signal]?
        var neighbors: [InitialsIndex.Neighbor]?
        var links: [UInt64: Double]?
        var suggestions: [Suggestion]?
        var familiarity: Double?
    }

    func predictions(_ history: UInt64, after context: String, limit: Int,
                     recent: ContinuationMemory.RecentWords? = nil, evidence: Evidence? = nil) -> [String] {
        guard history != 0, limit > 0 else { return [] }
        guard let links else { return predictions(history, limit: limit) }
        let hasTopicModel = history > 65535 && topics != nil
        var signals = hasTopicModel ? predictionSignals(after: context) : [:]
        let familiarity = history >> 48 != 0 && !signals.isEmpty
            ? prior(history, length: 4) + gain(history: 0, next: history, length: 4) : nil
        evidence?.topics = signals
        evidence?.familiarity = familiarity
        // Let a literal three-character match stand alone. Only back off
        // to a written pair when another trigger can corroborate it.
        var strongTriple = false
        if let familiarity, familiarity < 14, let written {
            let exact = written.collocations(after: history, allowPair: false)
            for (word, score) in exact where score >= 0.006 {
                signals[word, default: TopicIndex.Signal()].adjacent += 1.2 * score
                if word > 65535 { strongTriple = true }
            }
            if !strongTriple && signals.values.contains(where: { $0.related > 0 }) {
                let pair = history & 0xffff_ffff
                Self.corroborate(written.collocations(after: pair, allowPair: true), in: &signals)
            }
        }
        let known = suggestions(history, limit: 12)
        evidence?.suggestions = known
        evidence?.links = links.evidence(after: context)
        let hint = hasTopicModel ? known.first : nil
        let protected = hint.flatMap { hint -> String? in
            guard hint.key > 65535 else { return nil }
            // Also protect a leading single-character completion supported
            // by an explicit multi-character phrase, when still ranked first.
            return hint.source >= 2 || (!strongTriple && hint.source == 1 && hint.text.utf8.count == 3)
                ? hint.text : nil
        }
        let row = links.rerank(context, baseline: predictions(history, limit: 9, known: known), limit: 9,
                               recent: recent, signals: signals, protected: protected, familiarity: familiarity,
                               retrieved: evidence?.links)
        guard history >> 48 != 0, (familiarity ?? 0) < 14, let initials else { return Array(row.prefix(limit)) }
        evidence?.neighbors = initials.neighbors(after: context)
        let ranked = initials.continuations(after: context, row: row, protected: protected,
                                             signals: signals, retrieved: evidence?.neighbors)
        return Array(ranked.prefix(limit))
    }

    /// Preserve high-confidence word completions, then allow the corpus to
    /// fill the row. Predictions never enter the unfiltered spelling list.
    func predictions(_ history: UInt64, limit: Int) -> [String] {
        guard history != 0, limit > 0 else { return [] }
        return predictions(history, limit: limit, known: suggestions(history, limit: 12))
    }

    private func predictions(_ history: UInt64, limit: Int, known: [Suggestion]) -> [String] {
        guard let observed = continuation?.lookup(history), !observed.isEmpty else {
            return known.prefix(limit).map(\.text)
        }
        var result = [String]()
        func add(_ text: String) {
            if result.count < limit && !result.contains(text) { result.append(text) }
        }
        if let first = known.first, first.source > 0 {
            // A curated list often serves a whole group of related contexts.
            // Prefer the actual completion for this particular history if the
            // default never made the empirical list. Do not promote echoes.
            if first.key == history {
                if first.source == 3, let best = observed.first, !observed.contains(first.text),
                   Self.history(best) != history, first.text.utf8.count <= 6,
                   known.prefix(12).contains(where: { $0.text == best }) {
                    add(best)
                }
                let slots = first.source == 3 ? 3 : first.source == 2 ? 2 : 1
                for item in known.prefix(slots) where item.source == first.source { add(item.text) }
            } else if first.key > 65535 && (first.source >= 2 || known.count == 1 || observed.prefix(3).contains(first.text)) {
                add(first.text)
            }
        }
        for item in observed.prefix(4) { add(item) }
        // If only a short suffix matched, leave room for established
        // compounds that are rare in dialogue. Full-history evidence wins.
        if let first = known.first, first.key > 65535 && first.key != history {
            for item in known.lazy.filter({ $0.source == 1 }).prefix(3) { add(item.text) }
        }
        if let word = known.first(where: { $0.text.utf8.count > 6 && $0.source > 0 && $0.key > 65535 }) {
            add(word.text)
        }
        for item in observed { add(item) }
        for item in known { add(item.text) }
        return result
    }

    /// Prefer the longest suffix with reliable evidence. Never return a
    /// continuation after a non-Hanzi boundary or scan a vocabulary at runtime.
    func suggestions(_ history: UInt64, limit: Int, curatedOnly: Bool = false) -> [Suggestion] {
        guard history != 0, limit > 0 else { return [] }
        return file.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var previous: UInt64 = 0
            for shift in stride(from: 0, through: 48, by: 16) {
                let key = history & (UInt64.max >> shift)
                if previous == key { continue }
                previous = key
                guard let entry = position(key, bytes) else { continue }
                var p = bytes.int32(entry + 9)
                guard p >= lists, p < bytes.count else { continue }
                let size = Int(bytes[p])
                guard (1...16).contains(size) else { continue }
                p += 1
                if curatedOnly && (p >= bytes.count || bytes[p] >> 6 < 2) { continue }
                var items = [Suggestion]()
                items.reserveCapacity(min(size, limit))
                for _ in 0..<min(size, limit) {
                    guard p < bytes.count else { return [] }
                    let length = Int(bytes[p] & 63)
                    let source = Int(bytes[p] >> 6)
                    if curatedOnly && source < 2 { break }
                    p += 1
                    guard (3...18).contains(length), p + length <= bytes.count,
                          let text = String(validating: bytes[p..<p+length], as: UTF8.self),
                          text.unicodeScalars.allSatisfy({ (0x4e00..<0xa000).contains($0.value) }) else { return [] }
                    items.append(Suggestion(text: text, source: source, key: key))
                    p += length
                }
                return items
            }
            return []
        }
    }
}

private extension UnsafeRawBufferPointer {
    @inline(__always) func int32(_ offset: Int) -> Int {
        Int(loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian)
    }
}
