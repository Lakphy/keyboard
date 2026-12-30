import Foundation

/// KBN1. An optional residual network for contextual 2–4 letter initials.
/// It sees only verified readings. An independent link to the preceding
/// text is required before its score can displace the calibrated leader.
struct NeuralRanker: Sendable {
    private typealias Vector = SIMD16<Float>
    private static let capacity = 65_536
    private static let inputs = 12
    private static let directory = 32 + inputs * 64
    private static let records = directory + (capacity + 2) * 4
    private static let bytes = records + capacity * 40
    private let file: Data

    init(url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count == Self.bytes else { throw AssociationModel.Failure.corruptModel }
        try data.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            let header = [0x314e424b, Self.bytes, Self.capacity, 16, Self.inputs, 0]
            for (i, value) in header.enumerated() {
                guard b.neuralInt(4 * i) == value else { throw AssociationModel.Failure.corruptModel }
            }
            // Catch truncation and bit flips before serving a single score.
            var checksum = UInt64(0xcbf29ce484222325)
            for p in stride(from: 32, to: b.count, by: 8) {
                checksum = (checksum ^ b.loadUnaligned(fromByteOffset: p, as: UInt64.self)) &* 0x100000001b3
            }
            guard b.loadUnaligned(fromByteOffset: 24, as: UInt64.self) == checksum,
                  b.neuralInt(Self.directory) == 0,
                  b.neuralInt(Self.directory + Self.capacity * 4) == Self.capacity
            else { throw AssociationModel.Failure.corruptModel }
        }
        file = data
    }

    private static func vector(_ key: UInt64, _ b: UnsafeRawBufferPointer) -> Vector {
        let bucket = Int((key &* 0x9e3779b97f4a7c15) >> 48)
        let p = directory + 4 * bucket
        let lo = b.neuralInt(p), hi = b.neuralInt(p + 4)
        guard lo <= hi, hi <= capacity, hi - lo <= 64 else { return .zero }
        for i in lo..<hi {
            let pos = records + 40 * i
            guard key == b.loadUnaligned(fromByteOffset: pos, as: UInt64.self) else { continue }
            return Vector(b.loadUnaligned(fromByteOffset: pos + 8, as: SIMD16<Float16>.self))
        }
        return .zero
    }

    private static func score(_ entry: InitialsRanker.Entry, length: Int, context: Vector,
                              bytes b: UnsafeRawBufferPointer) -> Float {
        func projection(_ i: Int) -> Vector {
            b.loadUnaligned(fromByteOffset: 32 + i * 64, as: Vector.self)
        }
        let first = entry.key >> (16 * (length - 1))
        var x = context + (vector(entry.key, b) + vector(first, b) * 0.6)
        x += projection(0)
        x += projection(1) * ((entry.frequency - 7) * 0.25)
        x += projection(2) * ((entry.prior - 7) * 0.25)
        x += projection(3) * ((entry.lift - 3) * 0.25)
        x += projection(4) * (entry.link * 0.5)
        x += projection(5) * (entry.cue * 0.25)
        x += projection(6) * ((entry.crossing - 3) * 0.25)
        x += projection(7) * ((entry.intrinsic - 2) * 0.25)
        x += projection(8) * Float(length - 2)
        if entry.prior == 0 { x += projection(9) }
        if entry.cue > 0 { x += projection(10) }
        if entry.link > 0 { x += projection(11) }
        // A fixed signed readout lets either half of the ReLU layer
        // contribute a positive or negative correction to the prior.
        x.replace(with: Vector.zero, where: x .< Vector.zero)
        return Float(entry.score) + 0.5 * (x.lowHalf - x.highHalf).sum()
    }

    func promotion(_ row: [InitialsRanker.Entry], baseline: Int, history: UInt64, length: Int) -> Int {
        guard history > UInt16.max, (2...4).contains(length), row.count > 1,
              row[0].cue < 6.5, row[baseline].cue < 6.5 else { return baseline }
        let end = min(5, row.count)
        func eligible(_ i: Int) -> Bool {
            i != baseline && row[i].link > 0 && row[0].score - row[i].score <= 3
        }
        // Most shortlists have no such challenger. Skip even the context
        // lookup in that case, including on the first key of a composition.
        guard (0..<end).contains(where: eligible) else { return baseline }
        return file.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            let last = 0x10000 | (history & 0xffff)
            let pair = 0x1_0000_0000 | (history & 0xffff_ffff)
            let context = Self.vector(last, b) * 0.8 + Self.vector(pair, b) * 0.6
            var best = Self.score(row[baseline], length: length, context: context, bytes: b) + 0.25
            guard best.isFinite else { return baseline }
            var winner = baseline
            for i in 0..<end where eligible(i) {
                let score = Self.score(row[i], length: length, context: context, bytes: b)
                if score.isFinite && score > best { winner = i; best = score }
            }
            return winner
        }
    }
}

private extension UnsafeRawBufferPointer {
    func neuralInt(_ p: Int) -> Int { Int(loadUnaligned(fromByteOffset: p, as: UInt32.self)) }
}
