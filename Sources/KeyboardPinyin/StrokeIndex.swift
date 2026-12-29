import Foundation
import KeyboardCore

/// One bit per dictionary row, in frequency order. Each position has a
/// mask for each of the five strokes and one for any stroke at that position.
public struct StrokeIndex: Sendable {
    private enum Failure: Error { case invalidRow(Int), emptyIndex }
    private static let marks = Array("＊一丨丿丶乛")
    private static let limit = 128
    private let characters: [Unicode.Scalar]
    private let masks: [UInt64]
    private let blocks: Int

    public init(url: URL) throws {
        let bytes = Array(try String(contentsOf: url, encoding: .utf8).utf8)
        let rows = bytes.split { $0 == 10 || $0 == 13 }
        let blocks = (rows.count + 63) / 64
        var characters: [Unicode.Scalar] = []
        var masks: [UInt64] = []
        characters.reserveCapacity(rows.count)
        for (line, row) in rows.enumerated() where row.first != UInt8(ascii: "#") {
            guard let tab = row.firstIndex(of: 9), tab > row.startIndex,
                  let scalar = Unicode.Scalar(String(decoding: row[(tab + 1)...], as: UTF8.self)),
                  scalar.properties.isIdeographic else { throw Failure.invalidRow(line + 1) }
            let block = characters.count >> 6
            let bit = UInt64(1) << (characters.count & 63)
            for (position, byte) in row[..<tab].enumerated() {
                guard (UInt8(ascii: "1")...UInt8(ascii: "5")).contains(byte) else {
                    throw Failure.invalidRow(line + 1)
                }
                let base = position * Self.marks.count * blocks
                if base == masks.count {
                    masks.append(contentsOf: repeatElement(0, count: Self.marks.count * blocks))
                }
                masks[base + block] |= bit
                masks[base + Int(byte - UInt8(ascii: "0")) * blocks + block] |= bit
            }
            characters.append(scalar)
        }
        guard !characters.isEmpty else { throw Failure.emptyIndex }
        self.characters = characters
        self.masks = masks
        self.blocks = blocks
    }

    public func convert(_ input: String) -> Conversion? {
        guard input.utf8.first == UInt8(ascii: "u") else { return nil }
        var display = "画"
        var offsets: [Int] = []
        for key in input.utf8.dropFirst() {
            let stroke: Int
            switch key {
            case UInt8(ascii: "h"): stroke = 1
            case UInt8(ascii: "s"): stroke = 2
            case UInt8(ascii: "p"): stroke = 3
            case UInt8(ascii: "n"): stroke = 4
            case UInt8(ascii: "z"): stroke = 5
            case UInt8(ascii: "x"): stroke = 0
            default: return nil
            }
            display.append(Self.marks[stroke])
            offsets.append((offsets.count * Self.marks.count + stroke) * blocks)
        }
        let next = offsets.count * Self.marks.count * blocks
        guard !offsets.isEmpty, next <= masks.count else {
            return Conversion(markedText: display, candidates: [], match: .stroke)
        }
        var matches = [UInt64](repeating: .max, count: blocks)
        for offset in offsets {
            for block in matches.indices { matches[block] &= masks[offset + block] }
        }
        // The next position's wildcard separates complete codes from longer
        // ones. An alternate code for the same character must not take a slot.
        var seen: Set<Unicode.Scalar> = []
        var results: [Candidate] = []
        ranking: for exact in [true, false] {
            for block in matches.indices where matches[block] != 0 {
                let longer = next < masks.count ? masks[next + block] : 0
                var bits = matches[block] & (exact ? ~longer : longer)
                while bits != 0 {
                    let scalar = characters[block * 64 + bits.trailingZeroBitCount]
                    bits &= bits - 1
                    guard seen.insert(scalar).inserted else { continue }
                    results.append(Candidate(String(scalar), consumed: offsets.count + 1))
                    if results.count == Self.limit { break ranking }
                }
            }
        }
        return Conversion(markedText: display, candidates: results, match: .stroke)
    }
}
