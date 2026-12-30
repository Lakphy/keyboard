/// Dictionary stems complement the four-character statistical history.
/// Only build these rows offline, independently of preferences and personal
/// phrases. Alternative readings of the same word must not inflate its count.
struct ContinuationCompiler {
    private var weights: [String: UInt32] = [:]

    mutating func collect(_ text: String, frequency: UInt32) {
        guard (9...48).contains(text.utf8.count),
              text.unicodeScalars.allSatisfy({ (0x4e00...0x9fff).contains($0.value) }) else { return }
        weights[text] = max(weights[text] ?? 0, frequency)
    }

    func append(to groups: inout [String: [Word]]) {
        // Use the same exclusion policy as Tools/Language/build.py for
        // automatic continuations. The full word remains available in Pinyin.
        let excluded = Set("艹肏屌妓嫖淫奸婊逼屎尿滚操杀死贱傻蠢癌")
        let prefix = String(Unicode.Scalar(Lexicon.stemPrefix))
        for text in weights.keys.sorted() {
            guard let frequency = weights[text], frequency >= 3 else { continue }
            let length = text.utf8.count / 3
            guard length >= 4 else { continue }
            for split in max(3, length - 6)...min(10, length - 1) {
                let head = String(text.prefix(split)), tail = String(text.dropFirst(split))
                guard head != tail, !tail.contains(where: excluded.contains) else { continue }
                let standalone = weights[head] ?? 0
                // A long, incomplete stem is stronger evidence than an
                // independent word that also happens to begin another term.
                let strong = split >= 4
                    ? frequency >= 15 && UInt64(frequency) * 2 >= standalone
                    : standalone == 0 && frequency >= 20 && length - split >= 2
                if frequency < 15 && standalone > frequency { continue }
                let word = Word(text: tail, frequency: frequency, boundaries: 1,
                                match: strong ? .exact : .completion)
                groups[prefix + head, default: []].append(word)
            }
        }
    }
}

extension Lexicon {
    static let stemPrefix: UInt8 = 5

    /// Probe the longest matching Hanzi stem first. Keys consist entirely of
    /// three-byte Hanzi, so punctuation and mixed-script boundaries cannot
    /// match. An older index simply has no records in this namespace.
    func continuations(after context: String, baseline: [String]) -> [String] {
        guard context.utf8.count >= 9 else { return baseline }
        var bytes = [Self.stemPrefix] + context.utf8.suffix(30)
        for width in stride(from: (bytes.count - 1) / 3, through: 3, by: -1) {
            let start = bytes.count - width * 3 - 1
            bytes[start] = Self.stemPrefix
            let key = bytes[start...]
            let hits = matches(key, hash: key.reduce(Self.seed, Self.step), boundaries: 0, limit: 2, isFinal: true)
            guard let best = hits.first else { continue }
            let dominant = hits.count == 1 || best.frequency / 2 >= hits[1].frequency
            // Three characters also match many unrelated sentence endings.
            // Only promote a longer word when the entire context is its stem
            // and an independent statistical suggestion supports the tail.
            let reliable: Bool
            if width == 3 {
                // A competing shorter form can complete the same word
                // (中文输 → 入 / 入法). Do not count it as a different sense.
                let compatible = dominant || (best.frequency > hits[1].frequency
                    && best.text.hasPrefix(hits[1].text))
                reliable = best.match == .exact && bytes.count == 10 && compatible
                    && baseline.prefix(3).contains { !$0.isEmpty && best.text.hasPrefix($0) }
            } else {
                reliable = best.match == .exact && dominant
            }
            var row = baseline
            func offer(_ text: String, at slot: Int) {
                if let i = row.firstIndex(of: text) {
                    guard i > slot else { return }
                    row.remove(at: i)
                }
                row.insert(text, at: min(slot, row.count))
                if row.count > 9 { row.removeLast() }
            }
            // A tie (e.g. two destinations with a shared name) should not
            // decide the first choice by the order of dictionary entries.
            if width >= 4 && !dominant && hits[1].match == .exact {
                offer(best.text, at: 2)
                offer(hits[1].text, at: 3)
            } else {
                offer(best.text, at: reliable ? 0 : best.text.utf8.count > 3 ? 2 : 4)
            }
            return row
        }
        return baseline
    }
}
