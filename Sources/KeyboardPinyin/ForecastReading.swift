import KeyboardCore

/// Dictionary evidence prepared once per forecast. Keep heteronyms separate:
/// spelling a suggested word by concatenating character readings would invent
/// pronunciations, especially for names and polyphonic words.
public struct ForecastReading: Sendable {
    public let text: String
    private let spelling: [UInt8]
    private let initials: [UInt8]
    private let canRepair: Bool

    public static func lookupKey(_ spelling: String) -> [UInt8] {
        PinyinSpelling.lookupKey(Array(spelling.utf8))
    }

    fileprivate init?(text: String, entry: Word) {
        let code = Array(entry.text.utf8)
        let mask = entry.boundaries
        // The older index stores only the first letter. Skip it safely.
        guard entry.match == .exact, (2...24).contains(code.count),
              mask & 1 == 1, mask >> code.count == 0,
              mask.nonzeroBitCount == text.utf8.count / 3,
              code.allSatisfy({ (97...122).contains($0) }) else { return nil }
        self.text = text
        spelling = code
        initials = code.indices.compactMap { mask & (1 << $0) == 0 ? nil : code[$0] }
        canRepair = Lexicon.correctionLength.contains(code.count) && entry.frequency >= Lexicon.correctionFloor
    }

    /// No second pass through the correction index. Compare just this
    /// verified pronunciation to the current keys, using the same keyboard
    /// geometry as the decoder. An unfinished final syllable is not an edit.
    public func match(_ keys: [UInt8], allowInitials: Bool, allowRepair: Bool) -> Candidate.Reading? {
        if spelling == keys { return .exact }
        if allowInitials, initials == keys { return .abbreviated }
        guard allowRepair, canRepair, Lexicon.correctionLength.contains(keys.count),
              abs(keys.count - spelling.count) <= 1 else { return nil }
        let limit = min(keys.count, spelling.count)
        var i = 0
        while i < limit && keys[i] == spelling[i] { i += 1 }
        if keys.count == spelling.count {
            guard i < limit else { return nil }
            let swap = i + 1 < limit && keys[i] == spelling[i+1] && keys[i+1] == spelling[i]
            guard swap || Lexicon.adjacent(keys[i], spelling[i]) else { return nil }
            let next = i + (swap ? 2 : 1)
            guard keys[next...].elementsEqual(spelling[next...]) else { return nil }
        } else if keys.count < spelling.count {
            guard i < limit, keys[i...].elementsEqual(spelling[(i+1)...]) else { return nil }
        } else {
            guard i > 0 && keys[i] == keys[i-1],
                  keys[(i+1)...].elementsEqual(spelling[i...]) else { return nil }
        }
        return .correction
    }
}

extension Lexicon {
    public func forecastReadings(for text: String) -> [ForecastReading] {
        guard (2...4).contains(text.utf16.count), text.utf16.allSatisfy({ (0x4e00..<0xa000).contains($0) })
        else { return [] }
        let key = Array((Self.readingPrefix + text).utf8)
        return matches(key[...], hash: key.reduce(Self.seed, Self.step), boundaries: 1,
                       limit: 8, isFinal: true).compactMap { ForecastReading(text: text, entry: $0) }
    }
}
