import Foundation

extension Lexicon {
    /// Offline compiler shared by the command-line tool and fixture tests.
    public static func build(tsv: String, to url: URL) throws {
        var groups: [String: [Word]] = [:]
        var continuations = ContinuationCompiler()
        var count = 0
        let lines = tsv.split(whereSeparator: \.isNewline)
        var supplement = false
        var extraKeys = Set<String>()
        for (index, line) in lines.enumerated() {
            if line.hasPrefix("#") {
                if line == "# keyboard: supplementary phrases" { supplement = true }
                continue
            }
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 3, let frequency = UInt32(fields[2]), frequency > 0,
                  !fields[1].isEmpty, fields[1].utf8.count <= 255 else { throw Failure.invalidRow(index + 1) }
            let parts = fields[0].split(separator: " ")
            let full = parts.joined()
            guard (1...64).contains(full.utf8.count),
                  full.utf8.allSatisfy({ (97...122).contains($0) }) else { throw Failure.invalidRow(index + 1) }
            count += 1
            let text = String(fields[1])
            func add(_ alias: [Substring], _ type: Word.Match) {
                let group = alias.joined()
                // A mixed alias such as b-g-sh can also collide with four
                // independent initials. Record the keys actually emitted.
                if supplement && type == .short && (3...4).contains(group.utf8.count) {
                    extraKeys.insert(group)
                }
                let word = Word(text: text, frequency: frequency, boundaries: Word.mask(alias), match: type)
                groups[group, default: []].append(word)
            }
            add(parts, .exact)
            continuations.collect(text, frequency: frequency)
            let initials = parts.map { $0.prefix(1) }
            if parts.count == 1 {
                for length in 1..<full.utf8.count {
                    add([parts[0].prefix(length)], .partial)
                }
            } else {
                add(initials, .short)
                if frequency >= Self.correctionFloor, (2...6).contains(parts.count),
                   text.utf8.count == parts.count * 3,
                   text.unicodeScalars.allSatisfy({ (0x4e00...0x9fff).contains($0.value) }) {
                    Self.indexDeletions(full, text: text, frequency: frequency, groups: &groups)
                }
                if (2...4).contains(parts.count), text.utf8.count == parts.count * 3,
                   text.unicodeScalars.allSatisfy({ (0x4e00..<0xa000).contains($0.value) }) {
                    // Retain the complete pronunciation for fast validation of
                    // predicted words. Older clients only inspect its first byte.
                    let reading = Word(text: full, frequency: frequency, boundaries: Word.mask(parts), match: .exact)
                    groups[Self.readingPrefix + text, default: []].append(reading)
                    Self.indexCompletions(parts, initials: initials, word: text,
                                          frequency: frequency, groups: &groups)
                }
                // A longer dictionary entry can disambiguate its suffix
                // after a commit. This is evidence, not a new conversion:
                // the suffix must independently match the same initials.
                if (3...9).contains(parts.count), frequency >= 3,
                   text.unicodeScalars.count == parts.count,
                   text.unicodeScalars.allSatisfy({ (0x4e00..<0xa000).contains($0.value) }) {
                    for cut in max(1, parts.count - 5)...min(4, parts.count - 2) {
                        if cut == 1 && frequency < 50 { continue }
                        let tail = Array(initials.dropFirst(cut))
                        let key = Self.compoundPrefix + text.prefix(cut) + tail.joined()
                        let word = Word(text: String(text.dropFirst(cut)), frequency: frequency,
                                        boundaries: Word.mask(tail), match: .short)
                        groups[key, default: []].append(word)
                    }
                }
                // Offer the most frequent next syllable only after two complete ones.
                if parts.count >= 3 && frequency >= 100 {
                    add(Array(parts.dropLast()), .completion)
                }
                // Complete the last syllable as it is typed. Unlike a word
                // completion, this can take part in the final conversion.
                if frequency >= 100, let last = parts.last, last.count > 2 {
                    var prefix = parts
                    for length in 2..<last.count {
                        prefix[parts.count - 1] = last.prefix(length)
                        add(prefix, .partial)
                    }
                }
                // A retroflex initial can be typed in short or long form,
                // independently of the other syllables. Expand the Cartesian
                // product only for short words (at most 3^5 spellings).
                if frequency >= 30 {
                    if parts.count <= 5 {
                        var alias = parts
                        func expand(_ i: Int, abbreviated: Bool) {
                            guard i < parts.count else {
                                if abbreviated && alias != initials { add(alias, .short) }
                                return
                            }
                            let part = parts[i]
                            alias[i] = part
                            expand(i + 1, abbreviated: abbreviated)
                            guard part.count > 1 else { return }
                            alias[i] = initials[i]
                            expand(i + 1, abbreviated: true)
                            let onset = part.prefix(2)
                            if part.count > 2 && (onset == "zh" || onset == "ch" || onset == "sh") {
                                alias[i] = onset
                                expand(i + 1, abbreviated: true)
                            }
                            // An abbreviated prefix can be followed by the
                            // beginning of a full final syllable. Keep this
                            // below exact matches and avoid indexing rare stems.
                            if abbreviated && i == parts.count - 1 && frequency >= 500 && part.count > 2 {
                                for length in 2..<part.count {
                                    alias[i] = part.prefix(length)
                                    add(alias, .short)
                                }
                            }
                        }
                        expand(0, abbreviated: false)
                    } else {
                        for i in 1..<parts.count {
                            add(Array(parts.prefix(i) + initials.dropFirst(i)), .short)
                            add(Array(initials.prefix(i) + parts.dropFirst(i)), .short)
                        }
                        for i in parts.indices where ["zh", "ch", "sh"].contains(parts[i].prefix(2)) {
                            var short = initials
                            short[i] = parts[i].prefix(2)
                            add(short, .short)
                            var mixed = parts
                            mixed[i] = short[i]
                            add(mixed, .short)
                        }
                    }
                }
            }
        }
        guard count > 0 else { throw Failure.emptyDictionary }
        if !extraKeys.isEmpty {
            // Permit refinement below the usual mixed-spelling floor only
            // for initial groups shared with the supplementary dictionary.
            // Each word adds at most four spellings instead of a Cartesian
            // product. All lines have already passed the checks above.
            var refinements = [String: [Word]]()
            for line in lines where !line.hasPrefix("#") {
                let fields = line.split(separator: "\t")
                guard let frequency = UInt32(fields[2]), frequency < 30 else { continue }
                let parts = fields[0].split(separator: " ")
                guard (3...4).contains(parts.count) else { continue }
                let initials = parts.map { $0.prefix(1) }
                guard extraKeys.contains(initials.joined()) else { continue }
                for i in parts.indices where parts[i].count > 1 {
                    var alias = initials
                    alias[i] = parts[i]
                    let word = Word(text: String(fields[1]), frequency: frequency,
                                    boundaries: Word.mask(alias), match: .short, standaloneOnly: true)
                    refinements[alias.joined(), default: []].append(word)
                }
            }
            for (key, words) in refinements {
                // Keep direct readings and all established abbreviations in
                // their original order ahead of the refinements.
                if let prior = groups[key] {
                    guard prior.allSatisfy({ $0.match == .short && $0.frequency >= 30 }) else { continue }
                }
                groups[key, default: []].append(contentsOf: words)
            }
        }
        continuations.append(to: &groups)
        let extraGroups = groups.reduce(into: 0) { total, group in
            if group.value.count > 80, (2...5).contains(group.key.utf8.count),
               (group.key.utf8.first ?? 0) >= 97 {
                total += min(64, group.value.count - 80)
            }
        }
        var slots = 1
        while slots < 2 * (groups.count + extraGroups) { slots *= 2 }
        var offsets = [UInt32](repeating: 0, count: slots)
        var body = Data()
        body.reserveCapacity(count * 70)
        func write(_ key: String, _ list: [Word]) throws {
            let hash = key.utf8.reduce(seed, step)
            var slot = Int(truncatingIfNeeded: hash) & (slots - 1)
            var probes = 0
            while offsets[slot] != 0 {
                probes += 1
                guard probes < 256 else { throw Failure.corruptIndex }
                slot = (slot + 1) & (slots - 1)
            }
            offsets[slot] = UInt32(16 + slots * 4 + body.count).littleEndian
            body.append(UInt8(key.utf8.count))
            body.append(contentsOf: key.utf8)
            body.appendLE(UInt16(list.count))
            for word in list {
                body.append(word.match.rawValue | (word.standaloneOnly ? Word.standaloneFlag : 0))
                body.appendLE(word.frequency)
                body.appendLE(word.boundaries)
                body.append(UInt8(word.text.utf8.count))
                body.append(contentsOf: word.text.utf8)
            }
        }
        var prefixes = SpellingPrefixes()
        for key in groups.keys.sorted() {
            prefixes.insert(key)
            let words = groups[key]!.sorted { $0.rank > $1.rank }
            if key.utf8.first == Self.deletionPrefix {
                // A polyphonic word can have different restoration positions.
                try write(key, Array(words.prefix(16)))
                continue
            }
            if key.hasPrefix(Self.refinementPrefix) || key.hasPrefix(Self.longerPrefix) {
                var unique = Set<String>()
                let limit = key.hasPrefix(Self.longerPrefix) ? 32 : 48
                var entries = [Word]()
                for word in words where unique.insert(word.text).inserted {
                    entries.append(word)
                    if entries.count == limit { break }
                }
                try write(key, entries)
                continue
            }
            var seen = Set<String>()
            var sizes = [0, 0, 0, 0]
            var overflow = [Word]()
            let letters = key.utf8.count
            let list = words.filter { item in
                let type = Int(item.match.rawValue)
                // Keep contextual recall separate. Normal typing should see
                // exactly the same short, partial and full matches as before.
                if item.match == .short, sizes[type] == 80,
                   (2...5).contains(letters), item.boundaries.nonzeroBitCount == letters,
                   item.text.utf8.count == 3 * letters, overflow.count < 1_024 {
                    overflow.append(item)
                    return false
                }
                guard sizes[type] < [512, 80, 80, 5][type], seen.insert(item.text).inserted else { return false }
                sizes[type] += 1
                return true
            }
            try write(key, list)
            if !overflow.isEmpty {
                let partitions = Dictionary(grouping: overflow.filter { seen.insert($0.text).inserted }) {
                    Self.initialsPartition($0.text)
                }
                for id in partitions.keys.sorted() {
                    let suffix = String(Unicode.Scalar(UInt8(33 + id)))
                    try write(Self.initialsPrefix + key + suffix, partitions[id]!)
                }
            }
        }
        prefixes.append(to: &body)
        var data = Data()
        data.appendLE(magic)
        data.appendLE(UInt32(slots))
        data.appendLE(UInt32(count))
        data.appendLE(UInt32(16 + slots * 4 + body.count))
        offsets.withUnsafeBytes { data.append(contentsOf: $0) }
        data.append(body)
        try data.write(to: url, options: .atomic)
    }
}

private extension Word {
    /// Rank once at compile time so the decoder only needs one lookup per
    /// suffix. Prefer an exact reading unless its frequency is very low
    /// relative to a word with a still-incomplete last syllable.
    var rank: (Int, UInt64) {
        let weight = UInt64(frequency)
        switch match {
        case .exact: return (4, weight * 128)
        case .partial where boundaries != 1: return (4, weight)
        // Keep a valid Pinyin prefix ("zh", "zho") together, ahead of
        // competing initials. English autocomplete stays below initials.
        case .partial: return ((text.utf8.first ?? 0) >= 128 ? 3 : 1, weight)
        case .short: return (2, weight)
        case .completion: return (0, weight)
        }
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
