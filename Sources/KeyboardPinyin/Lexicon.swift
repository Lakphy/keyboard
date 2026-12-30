import Foundation

struct Word: Sendable {
    enum Match: UInt8, Sendable { case exact, short, partial, completion }
    var text: String
    var frequency: UInt32
    /// Bit i means a syllable starts before byte i in this alias.
    var boundaries: UInt64
    var match: Match

    // The high bit marks a standalone spelling. These low-frequency
    // refinements must not introduce edges inside unrelated sentences.
    static let standaloneFlag: UInt8 = 0x80
    var standaloneOnly = false

    static func mask<S: StringProtocol>(_ parts: [S]) -> UInt64 {
        var bits: UInt64 = 0
        var offset = 0
        for part in parts {
            bits |= 1 << offset
            offset += part.utf8.count
        }
        return bits
    }
}

/// Read-only, memory-mapped hash table. Each slot stores an offset into the
/// variable-width groups. A byte comparison resolves collisions. No pointers
/// escape withUnsafeBytes, and every file-derived range is bounds checked.
public struct Lexicon: Sendable {
    static let magic: UInt32 = 0x3344_424B
    private let file: Data
    private let slots: Int
    let prefixes: SpellingPrefixes?
    public let count: Int
    public enum Failure: Error { case corruptIndex, invalidRow(Int), emptyDictionary }

    public init(url: URL) throws {
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        guard data.count >= 16 else { throw Failure.corruptIndex }
        let (magic, slots, count, expected) = data.withUnsafeBytes { bytes in
            (bytes.u32(0), Int(bytes.u32(4)), Int(bytes.u32(8)), Int(bytes.u32(12)))
        }
        guard magic == Self.magic, data.count == expected, count > 0, slots.nonzeroBitCount == 1,
              16 + slots * 4 < data.count else { throw Failure.corruptIndex }
        self.slots = slots
        self.count = count
        prefixes = SpellingPrefixes(file: data, minimumOffset: 16 + slots * 4)
        file = data
    }

    static let seed: UInt64 = 14695981039346656037
    static func step(_ hash: UInt64, _ byte: UInt8) -> UInt64 {
        (hash ^ UInt64(byte)) &* 1099511628211
    }

    typealias Lookup = (ArraySlice<UInt8>, UInt64, UInt64, Int, Bool, Bool, inout [Word]) -> Word?

    /// Borrow the mapped buffer once for the segmentation pass. The nested
    /// lookup is nonescaping, so no pointer outlives withUnsafeBytes.
    @inline(__always)
    func withLookup<Result>(_ body: (Lookup) -> Result) -> Result {
        file.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            body { key, hash, boundaries, limit, isFinal, prefixOnly, result in
                matches(in: bytes, key: key, hash: hash, boundaries: boundaries, limit: limit,
                        isFinal: isFinal, prefixOnly: prefixOnly, into: &result)
            }
        }
    }

    func matches(_ key: ArraySlice<UInt8>, hash: UInt64, boundaries: UInt64, limit: Int,
                 isFinal: Bool) -> [Word] {
        withLookup { lookup in
            var words: [Word] = []
            let first = lookup(key, hash, boundaries, limit, isFinal, false, &words)
            if limit == 1, let first { words.append(first) }
            return words
        }
    }

    @inline(__always)
    private func matches(in bytes: UnsafeRawBufferPointer, key: ArraySlice<UInt8>, hash: UInt64,
                         boundaries: UInt64, limit: Int, isFinal: Bool, prefixOnly: Bool,
                         into result: inout [Word]) -> Word? {
        var slot = Int(truncatingIfNeeded: hash) & (slots - 1)
        for _ in 0..<min(slots, 256) {
            var p = Int(bytes.u32(16 + slot * 4))
            guard p > 0, p + key.count + 3 <= bytes.count else { return nil }
            guard bytes[p] == key.count, key.elementsEqual(bytes[p+1 ..< p+1+key.count]) else {
                slot = (slot + 1) & (slots - 1)
                continue
            }
            p += 1 + key.count
            let n = Int(bytes[p]) + 256 * Int(bytes[p+1])
            p += 2
            if limit > 1 { result.reserveCapacity(min(n, limit)) }
            for _ in 0..<n {
                guard p + 14 <= bytes.count else { break }
                let tag = bytes[p]
                guard let type = Word.Match(rawValue: tag & ~Word.standaloneFlag) else { break }
                // Standalone refinements follow all established readings.
                if tag & Word.standaloneFlag != 0 && (!isFinal || key.startIndex != 0) { break }
                // One-letter keys cannot abbreviate multiple syllables.
                // Exact matches precede the single-letter stem suggestions.
                if !isFinal && key.count == 1 && type == .partial { break }
                let frequency = bytes.u32(p + 1)
                let mask = UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: p + 5, as: UInt64.self))
                let size = Int(bytes[p + 13])
                p += 14
                guard p + size <= bytes.count else { break }
                if mask & boundaries == boundaries && (isFinal || (type != .partial && type != .completion)) {
                    // Prefix selection only exposes exact words. Keep the
                    // first abbreviation when needed for segmentation.
                    if prefixOnly && type == .short && !result.isEmpty { break }
                    let word = Word(text: String(decoding: bytes[p ..< p+size], as: UTF8.self),
                                    frequency: frequency, boundaries: mask, match: type)
                    // Most suffix probes need only the first matching word.
                    if limit == 1 { return word }
                    result.append(word)
                    if result.count == limit { break }
                }
                p += size
            }
            return result.first
        }
        return nil
    }
}

private extension UnsafeRawBufferPointer {
    func u32(_ index: Int) -> UInt32 {
        UInt32(littleEndian: loadUnaligned(fromByteOffset: index, as: UInt32.self))
    }
}
