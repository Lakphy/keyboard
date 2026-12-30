import Foundation

/// KBS1. Each word has two conditional estimates per destination: the immediate
/// successor and an association with a more distant word in the same clause.
struct TopicIndex: Sendable {
    struct Signal {
        var adjacent: Double = 0
        var related: Double = 0
    }

    private let file: Data
    private let shift: Int
    private let records: Int
    private let count: Int
    private let start: Int

    init(url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 24 else { throw AssociationModel.Failure.corruptModel }
        let h = data.withUnsafeBytes { (b: UnsafeRawBufferPointer) in (0..<6).map { b.topicInt(4 * $0) } }
        guard h[0] == 0x3153424b, h[1] == data.count, (1...24).contains(h[2]),
              h[3] > 0, h[4] < h[1], h[5] == 0 else { throw AssociationModel.Failure.corruptModel }
        shift = 64 - h[2]
        records = 24 + ((1 << h[2]) + 1) * 4
        count = h[3]
        start = h[4]
        guard records + 16 * count == start, (data.count - start).isMultiple(of: 12)
        else { throw AssociationModel.Failure.corruptModel }
        file = data
    }

    private func position(_ key: UInt64, in bytes: UnsafeRawBufferPointer) throws -> Int? {
        let slot = Int((key &* 0x9e3779b97f4a7c15) >> shift)
        let lo = bytes.topicInt(24 + slot * 4), hi = bytes.topicInt(28 + slot * 4)
        guard lo <= hi, hi <= count, hi - lo <= 64 else { throw AssociationModel.Failure.corruptModel }
        for i in lo..<hi {
            let p = records + 16 * i
            if bytes.topicKey(p) == key { return p }
        }
        return nil
    }

    /// Scan backwards, preferring the longest lexical trigger. Duplicate
    /// occurrences of a token only contribute once. Never cross punctuation.
    func evidence(after context: String, initials: Bool = false) -> [UInt64: Signal] {
        var history = [UInt64]()
        history.reserveCapacity(12)
        for c in context.unicodeScalars.suffix(12).reversed() {
            guard (0x4e00..<0xa000).contains(c.value) else { break }
            history.append(UInt64(c.value))
        }
        guard !history.isEmpty else { return [:] }
        do {
            return try file.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                var scores = [UInt64: Signal](minimumCapacity: initials ? 192 : 48)
                var i = 0, used = [UInt64]()
                while i < history.count && used.count < 5 {
                    let minimum = i == 0 ? 1 : 2
                    let width = min(history.count - i, 4)
                    if width < minimum { break }
                    var token: UInt64 = 0
                    for j in 0..<width { token |= history[i + j] << (16 * j) }
                    var length = width
                    while length >= minimum {
                        defer { length -= 1 }
                        if let p = try position(token, in: bytes), bytes.topicShort(p + 14) >= 8 {
                            if !used.contains(token) {
                                used.append(token)
                                let pos = start + bytes.topicInt(p + 8), n = bytes.topicShort(p + 12)
                                guard (1...192).contains(n), pos + 12 * n <= bytes.count,
                                      (pos - start).isMultiple(of: 12)
                                else { throw AssociationModel.Failure.corruptModel }
                                let decay = 1.0 / (1 + 0.16 * Double(i))
                                let limit = initials ? n : min(n, i == 0 ? 28 : 14)
                                for j in 0..<limit {
                                    let q = pos + 12 * j
                                    let term = bytes.topicKey(q)
                                    let direct = Double(bytes.topicShort(q + 8)) / 65535
                                    let distant = Double(bytes.topicShort(q + 10)) / 65535
                                    if i == 0 {
                                        scores[term, default: Signal()].adjacent = direct * direct
                                    } else if term > 65535 && distant > 0 {
                                        scores[term, default: Signal()].related += distant * distant * decay
                                    }
                                }
                            }
                            i += length - 1
                            break
                        }
                        token &= UInt64.max >> (16 * (5 - length))
                    }
                    i += 1
                }
                return scores
            }
        } catch { return [:] }
    }
}

private extension UnsafeRawBufferPointer {
    @inline(__always) func topicShort(_ offset: Int) -> Int {
        Int(loadUnaligned(fromByteOffset: offset, as: UInt16.self).littleEndian)
    }
    @inline(__always) func topicInt(_ offset: Int) -> Int {
        Int(loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian)
    }
    @inline(__always) func topicKey(_ offset: Int) -> UInt64 {
        loadUnaligned(fromByteOffset: offset, as: UInt64.self).littleEndian
    }
}
