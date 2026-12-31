import KeyboardCore

/// Small overlay for *new* compounds. The public lexicon supplies every
/// syllable; inferred corrections, stem completions and initials cannot create
/// pronunciations. Only a repeated pair reaches the owner's local snapshot.
final class DiscoveredTerms {
    static let capacity = 1_024

    struct Record: Codable, Equatable, Sendable {
        let text: String
        let spelling: String
        let split: Int     // Hanzi in the first part
        let cut: Int       // letters in the first part
        let support: Int
    }

    private struct Part {
        let text: String
        let code: String
        let initials: String
    }

    private struct Key: Hashable {
        let text: String
        let code: String
    }

    private struct Entry {
        let record: Record
        let initials: String
        let order: UInt64

        init(_ a: Part, _ b: Part, support: Int, order: UInt64) {
            record = Record(text: a.text + b.text, spelling: a.code + b.code,
                            split: a.text.utf8.count / 3, cut: a.code.utf8.count, support: support)
            initials = a.initials + b.initials
            self.order = order
        }

        var key: Key { Key(text: record.text, code: record.spelling) }
    }

    private let lexicon: Lexicon
    private var entries = [Key: Entry]()
    private var index = [String: Set<Key>]()
    // Single observations are short-lived, process-random fingerprints.
    private var pending = [Int: (word: Int, stamp: UInt64)]()
    private var previous: (part: Part, context: Int)?
    private var serial: UInt64 = 0
    private(set) var revision: UInt64 = 0

    var records: [Record] {
        entries.values.sorted { $0.order < $1.order }.map(\.record)
    }

    init(lexicon: Lexicon, records: [Record] = []) {
        self.lexicon = lexicon
        guard records.count <= Self.capacity else { return }
        // Stored pronunciation and popularity never bypass current lexicon
        // checks. A future dictionary may now contain a former discovery.
        for r in records {
            guard (2...16).contains(r.support), Self.valid(r.text),
                  (2...36).contains(r.spelling.utf8.count), r.spelling.utf8.allSatisfy({ (97...122).contains($0) }),
                  (1..<r.text.utf8.count / 3).contains(r.split), (1..<r.spelling.utf8.count).contains(r.cut),
                  let a = read(String(r.spelling.prefix(r.cut)), String(r.text.prefix(r.split))),
                  let b = read(String(r.spelling.dropFirst(r.cut)), String(r.text.dropFirst(r.split))),
                  eligible(a, b), read(r.spelling, r.text) == nil else { continue }
            serial += 1
            let entry = Entry(a, b, support: r.support, order: serial)
            if entries[entry.key] == nil { put(entry) }
        }
    }

    private static func valid(_ text: String) -> Bool {
        (3...18).contains(text.utf8.count) && text.unicodeScalars.allSatisfy { (0x4e00..<0xa000).contains($0.value) }
    }

    private static let particles: Set<String> = [
        "的", "了", "着", "过", "啊", "吗", "呢", "吧", "呀", "么", "也", "是", "有", "我", "你", "他", "她",
        "我们", "你们", "他们", "这个", "那个", "一个", "可以", "就是", "然后", "因为", "所以", "但是", "还是"
    ]

    private func eligible(_ a: Part, _ b: Part) -> Bool {
        a.text != b.text && a.text.utf8.count <= 12 && b.text.utf8.count <= 12 &&
            a.text.utf8.count + b.text.utf8.count <= 18 &&
            !Self.particles.contains(a.text) && !Self.particles.contains(b.text)
    }

    /// A dictionary boundary is required for each Hanzi. Verify apostrophes
    /// against it instead of dropping them before look-up.
    private func read(_ code: String, _ text: String, forced: UInt64 = 0) -> Part? {
        let bytes = Array(code.utf8)
        let n = text.utf8.count / 3
        guard n > 0, (n...6 * n).contains(bytes.count) else { return nil }
        let words = lexicon.matches(bytes[...], hash: bytes.reduce(Lexicon.seed, Lexicon.step),
                                    boundaries: forced, limit: 512, isFinal: false)
        guard let word = words.first(where: { $0.match == .exact && $0.text == text }),
              word.boundaries & 1 != 0, word.boundaries >> bytes.count == 0,
              word.boundaries.nonzeroBitCount == n else { return nil }
        let initials = bytes.indices.filter { word.boundaries & (1 << $0) != 0 }.map { bytes[$0] }
        return Part(text: text, code: code, initials: String(decoding: initials, as: UTF8.self))
    }

    /// A joined selection can also be a new term (e.g. confirmed in pieces
    /// inside a single composition). Require one unambiguous two-part parse.
    private func split(_ code: String, _ text: String, forced: UInt64) -> (Part, Part)? {
        let letters = code.utf8.count, n = text.utf8.count / 3
        guard n >= 2, (n...6 * n).contains(letters) else { return nil }
        var found: (Part, Part)?
        for cut in 1..<letters {
            let first = String(code.prefix(cut))
            let rest = String(code.dropFirst(cut))
            let mask = forced & ((1 << cut) - 1)
            for count in max(1, n - 4)...min(n - 1, 4) {
                guard (count...6 * count).contains(cut),
                      (n - count...6 * (n - count)).contains(letters - cut),
                      let a = read(first, String(text.prefix(count)), forced: mask),
                      let b = read(rest, String(text.dropFirst(count)), forced: forced >> cut),
                      eligible(a, b) else { continue }
                guard found == nil else { return nil }
                found = (a, b)
            }
        }
        return found
    }

    /// Call on any break in adjacency, including host, language or caret
    /// changes. An old receipt cannot re-establish a broken sequence.
    func reset() {
        serial &+= 1
        previous = nil
    }

    func forget(_ text: String) {
        reset()
        let word = text.hashValue
        pending = pending.filter { $0.value.word != word }
        for entry in entries.values where entry.record.text == text {
            remove(entry)
            revision &+= 1
        }
    }

    @discardableResult
    func learn(input: String?, text: String, context: String,
               isBlocked: (String) -> Bool = { _ in false }) -> (() -> Void)? {
        let prior = previous
        reset()
        let stamp = serial
        guard let input, Self.valid(text), (1...41).contains(input.utf8.count) else { return nil }
        var typed = [UInt8]()
        var forced: UInt64 = 0
        for byte in input.utf8 {
            if byte == 39 {
                guard !typed.isEmpty, forced & (1 << typed.count) == 0 else { return nil }
                forced |= 1 << typed.count
            } else {
                guard (97...122).contains(byte), typed.count < 36 else { return nil }
                typed.append(byte)
            }
        }
        guard forced >> typed.count == 0 else { return nil }
        let code = String(decoding: PinyinSpelling.lookupKey(typed, boundaries: forced), as: UTF8.self)
        let a: Part, b: Part
        if let current = read(code, text, forced: forced) {
            guard text.utf8.count <= 12, !Self.particles.contains(text) else { return nil }
            // Bind the ephemeral left side to exactly the confirmed 48-Hanzi
            // window the input controller will pass on the next commit.
            previous = (current, String((context.suffix(48) + text).suffix(48)).hashValue)
            guard let prior, context.hashValue == prior.context, context.hasSuffix(prior.part.text),
                  eligible(prior.part, current), read(prior.part.code + code, prior.part.text + text) == nil else {
                return { [weak self] in
                    guard let self, self.serial == stamp else { return }
                    self.reset()
                }
            }
            (a, b) = (prior.part, current)
        } else {
            guard let pair = split(code, text, forced: forced) else { return nil }
            (a, b) = pair
        }

        let key = Key(text: a.text + b.text, code: a.code + b.code)
        guard !isBlocked(key.text) else { return nil }
        let fingerprint = key.hashValue
        let old = entries[key]
        let first = pending[fingerprint]
        if old == nil && (first == nil || stamp &- (first?.stamp ?? 0) > 2_048) {
            let victim = first == nil && pending.count >= 512 ? pending.min { $0.value.stamp < $1.value.stamp } : nil
            if let victim { pending[victim.key] = nil }
            pending[fingerprint] = (key.text.hashValue, stamp)
            return { [weak self] in
                guard let self, self.serial == stamp else { return }
                self.reset()
                self.pending[fingerprint] = first
                if let victim { self.pending[victim.key] = victim.value }
            }
        }

        pending[fingerprint] = nil
        let victim = old == nil && entries.count >= Self.capacity
            ? entries.values.min { $0.order < $1.order } : nil
        if let victim { remove(victim) }
        if let old { remove(old) }
        let entry = Entry(a, b, support: min(16, (old?.record.support ?? 1) + 1), order: stamp)
        put(entry)
        revision &+= 1
        return { [weak self] in
            guard let self, self.serial == stamp else { return }
            self.reset()
            self.remove(entry)
            self.pending[fingerprint] = first
            if let old { self.put(old) }
            if let victim { self.put(victim) }
            self.revision &+= 1
        }
    }

    private func put(_ entry: Entry) {
        let key = entry.key
        entries[key] = entry
        index[key.code, default: []].insert(key)
        index[entry.initials, default: []].insert(key)
    }

    private func remove(_ entry: Entry) {
        let key = entry.key
        entries[key] = nil
        for code in [key.code, entry.initials] {
            index[code]?.remove(key)
            if index[code]?.isEmpty == true { index[code] = nil }
        }
    }

    /// One alternative at most. Prefer the full reading over homographic
    /// initials, then evidence and recency. Never take the existing leader
    /// or replace a partial candidate with a different consumed span.
    func promote(_ row: inout [Candidate], input: String) {
        guard !entries.isEmpty, (2...36).contains(input.utf8.count) else { return }
        let code = input.utf8.contains(118)
            ? String(decoding: PinyinSpelling.lookupKey(Array(input.utf8)), as: UTF8.self) : input
        guard let bucket = index[code] else { return }
        func rank(_ entry: Entry) -> (Int, Int, UInt64) {
            (entry.record.spelling == code ? 1 : 0, entry.record.support, entry.order)
        }
        guard let best = bucket.lazy.compactMap({ self.entries[$0] }).max(by: { rank($0) < rank($1) }) else { return }
        let record = best.record
        let target = record.spelling == code ? 1 : max(1, 5 - record.support)
        if let old = row.firstIndex(where: { $0.text == record.text }) {
            guard old > target, row[old].consumed == input.utf8.count, !row[old].isSupplementary else { return }
            row.remove(at: old)
        }
        row.insert(Candidate(record.text, consumed: input.utf8.count), at: min(row.count, target))
    }
}
