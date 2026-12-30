import Foundation

/// A negative lookup filter for the word graph. Each three-letter prefix
/// knows the lengths of every full spelling, abbreviation and stem below it.
/// A set bit only authorizes a lookup. The dictionary still verifies the key.
/// The optional footer keeps older KBD3 dictionaries readable by this engine.
struct SpellingPrefixes: Sendable {
    private static let signature: UInt64 = 0x315846505F44424B // KBD_PFX1
    private static let slots = 26 * 26 * 26
    private var masks: [UInt64]

    init() {
        masks = Array(repeating: 0, count: Self.slots)
    }

    init?(file: Data, minimumOffset: Int) {
        let end = file.count - MemoryLayout<UInt64>.stride
        let start = end - Self.slots * MemoryLayout<UInt64>.stride
        guard start >= minimumOffset else { return nil }
        let valid = file.withUnsafeBytes {
            UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: end, as: UInt64.self)) == Self.signature
        }
        guard valid else { return nil }
        masks = file.withUnsafeBytes { bytes in
            (0..<Self.slots).map { i in
                UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: start + i * 8, as: UInt64.self))
            }
        }
    }

    /// Called only for the spelling alphabet validated at the decoder and
    /// compiler boundaries. Internal namespaces never index into this table.
    @inline(__always)
    private static func slot(_ a: UInt8, _ b: UInt8, _ c: UInt8) -> Int {
        (Int(a) - 97) * 676 + (Int(b) - 97) * 26 + Int(c) - 97
    }

    mutating func insert(_ key: String) {
        let utf8 = key.utf8
        guard utf8.count >= 3, let first = utf8.first, (97...122).contains(first) else { return }
        let i = utf8.index(after: utf8.startIndex)
        let index = Self.slot(first, utf8[i], utf8[utf8.index(after: i)])
        masks[index] |= 1 << (utf8.count - 1)
    }

    @inline(__always)
    func lengths(_ keys: [UInt8], from start: Int) -> UInt64 {
        guard start + 2 < keys.count else { return 3 }
        return masks[Self.slot(keys[start], keys[start + 1], keys[start + 2])] | 3
    }

    func append(to data: inout Data) {
        masks.map(\.littleEndian).withUnsafeBytes { data.append(contentsOf: $0) }
        Swift.withUnsafeBytes(of: Self.signature.littleEndian) { data.append(contentsOf: $0) }
    }
}
