import Foundation

/// Complement the lexical and nearest-neighbor pools with boundary-aware
/// estimates. A skipped character can survive an entirely novel suffix.
struct RecallIndex: Sendable {
    struct Support {
        var direct = SIMD2<Float>.zero
        var backoff = SIMD2<Float>.zero
        var skipped = SIMD2<Float>.zero
        var hits: Float = 0
        var merit: Float {
            max(direct.max(), 0.24 * backoff.max(), 0.35 * skipped.max()) + 0.10 * skipped.max()
        }
    }
    private let bytes: Data
    private let entries: Int
    private let count: Int
    private let body: Int

    init(url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 12 else { throw AssociationModel.Failure.corruptModel }
        let header = data.withUnsafeBytes { b in
            (0..<3).map { Int(b.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)) }
        }
        entries = 12 + ((1 << 19) + 1) * 4
        count = header[1]
        body = entries + count * 12
        let end = entries - 4, size = count
        guard header[0] == 0x3159424b, count > 0, header[2] > 0,
              header[2].isMultiple(of: 12), body + header[2] == data.count,
              data.withUnsafeBytes({ $0.loadUnaligned(fromByteOffset: end, as: UInt32.self) == size })
        else { throw AssociationModel.Failure.corruptModel }
        bytes = data
    }

    func evidence(after context: String) -> [UInt64: Support] {
        var suffix = [UInt32]()
        for s in context.unicodeScalars.suffix(7).reversed() {
            guard (0x4e00..<0xa000).contains(s.value) else { break }
            suffix.append(s.value)
        }
        guard suffix.count >= 4 else { return [:] }
        return bytes.withUnsafeBytes { b in
            var result = [UInt64: Support](minimumCapacity: 64)
            func integer(_ p: Int) -> Int { Int(b.loadUnaligned(fromByteOffset: p, as: UInt32.self)) }
            func accumulate(_ key: UInt32, _ distance: Int) {
                let pos = 12 + 4 * Int((key &* 2654435761) >> 13)
                let lo = integer(pos), hi = integer(pos + 4)
                guard lo < hi, hi <= count, hi - lo <= 128 else { return }
                for i in lo..<hi {
                    let p = entries + 12 * i
                    guard integer(p) == key else { continue }
                    let offset = integer(p + 4), n = integer(p + 8)
                    guard (1...48).contains(n), offset.isMultiple(of: 12),
                          body + offset + 12 * n <= b.count else { return }
                    for j in 0..<min(n, 16) {
                        let q = body + offset + 12 * j
                        let term = b.loadUnaligned(fromByteOffset: q, as: UInt64.self)
                        let r = SIMD2<Float>(b.loadUnaligned(fromByteOffset: q + 8, as: SIMD2<UInt16>.self)) / 60000
                        if distance == 0 { result[term, default: Support()].backoff = r * r }
                        else if distance == 1 { result[term, default: Support()].direct = r * r }
                        else {
                            result[term, default: Support()].skipped += r * r / (1 + Float(distance) * 0.18)
                            result[term, default: Support()].hits += 1
                        }
                    }
                    return
                }
            }
            accumulate(suffix[0], 0)
            accumulate(suffix[1] << 16 | suffix[0], 1)
            for i in 2..<suffix.count where !suffix[2..<i].contains(suffix[i]) {
                accumulate((suffix[i] + 0x5200) << 16 | suffix[0], i)
            }
            return result
        }
    }
}
