import Foundation

/// KBX1. Active whole-word retrieval independent of the initial candidate list.
/// Four literal suffix orders back off to lexical evidence across intervening
/// text. All words are dictionary entries with repeated corpus observations.
struct ExpandedIndex: Sendable {
    struct Hit: Sendable, Equatable {
        let word: UInt64
        var score: Float = 0
        var depth = 0
        var support = 0
        var agreement = 0
        var terminal: Float = 0
        var chat: Float = 0
        var article: Float = 0
        var related: Float = 0
    }

    let vocabularyCount: Int
    private let file: Data
    private let keyCount: Int
    private let edgeCount: Int
    private let words: Int
    private let edges: Int
    private static let buckets = 1 << 20
    private static let keys = 32 + 4 * (buckets + 1)

    init(url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= Self.keys else { throw AssociationModel.Failure.corruptModel }
        let header = data.withUnsafeBytes { b in
            (0..<8).map { Int(b.loadUnaligned(fromByteOffset: 4 * $0, as: UInt32.self)) }
        }
        vocabularyCount = header[1]
        keyCount = header[2]
        edgeCount = header[3]
        words = Self.keys + 16 * keyCount
        edges = words + 8 * vocabularyCount
        let finalIndex = data.withUnsafeBytes {
            Int($0.loadUnaligned(fromByteOffset: Self.keys - 4, as: UInt32.self))
        }
        guard header[0] == 0x3158424b, vocabularyCount > 0, keyCount > 0, edgeCount > 0,
              header[4] == Self.buckets, header[5] == data.count,
              header[6] == 0, header[7] == 0, finalIndex == keyCount,
              edges + 12 * edgeCount == data.count else { throw AssociationModel.Failure.corruptModel }
        file = data
    }

    func suggestions(after context: String, limit: Int = 12) -> [Hit] {
        guard limit > 0 else { return [] }
        var chars = SIMD16<UInt16>.zero
        var n = 0
        for scalar in context.unicodeScalars.reversed() {
            guard n < 9, (0x4e00..<0xa000).contains(scalar.value) else { break }
            chars[n] = UInt16(scalar.value)
            n += 1
        }
        guard n > 0 else { return [] }
        var history: UInt64 = 0
        for i in 0..<min(4, n) { history |= UInt64(chars[i]) << (16 * i) }

        return file.withUnsafeBytes { b -> [Hit] in
            var pool = [UInt64: Hit](minimumCapacity: 64)
            func u32(_ p: Int) -> Int { Int(b.loadUnaligned(fromByteOffset: p, as: UInt32.self)) }
            func u64(_ p: Int) -> UInt64 { b.loadUnaligned(fromByteOffset: p, as: UInt64.self) }
            func add(_ key: UInt64, depth: Int, weight: Float) {
                let slot = Int((key &* 11400714819323198485) >> 44)
                let lo = u32(32 + slot * 4), hi = u32(36 + slot * 4)
                guard lo < hi, hi <= keyCount, hi - lo <= 64 else { return }
                for i in lo..<hi {
                    let p = Self.keys + i * 16
                    guard u64(p) == key else { continue }
                    let base = u32(p + 8), size = u32(p + 12)
                    guard size > 0, size <= 32, base + size <= edgeCount else { return }
                    for j in 0..<size {
                        let q = edges + (base + j) * 12
                        let id = u32(q)
                        guard id < vocabularyCount else { continue }
                        let word = u64(words + 8 * id)
                        guard word > 65535 else { continue }
                        let mask = UInt64.max >> (word.leadingZeroBitCount & ~15)
                        guard history & mask != word else { continue }
                        let quantized = b.loadUnaligned(fromByteOffset: q + 4, as: SIMD4<UInt16>.self)
                        guard quantized[3] >= 3 else { continue }
                        let r = SIMD4<Float>(quantized) * (1 / 65535)
                        let v = r * r
                        let probability = 0.36 * v[0] + 0.22 * v[1] + 0.42 * v[2]
                        guard probability > 0 else { continue }
                        var hit = pool[word] ?? Hit(word: word)
                        hit.support = max(hit.support, Int(quantized[3]))
                        hit.agreement += 1
                        if depth == 0 {
                            hit.related = max(hit.related, probability * weight)
                        } else {
                            hit.depth = depth
                            hit.chat = max(hit.chat, v[0])
                            hit.article = max(hit.article, v[1])
                            hit.terminal = max(hit.terminal, v[2])
                            hit.score += probability * weight
                        }
                        pool[word] = hit
                    }
                    return
                }
            }
            // Keep strong evidence from lower orders even for a seen suffix.
            let weights = SIMD4<Float>(0.13, 0.38, 0.47, 0.58)
            for d in 1...min(4, n) {
                add(history & (UInt64.max >> (64 - d * 16)), depth: d, weight: weights[d - 1])
            }
            // The training anchor is a two-character word before the nearest
            // preceding token. Probe all possible boundaries without running
            // a second word segmentation or counting the same anchor twice.
            if n >= 4 {
                var used = SIMD8<UInt32>.zero
                for i in 2..<(n - 1) {
                    let pair = UInt32(chars[i + 1]) << 16 | UInt32(chars[i])
                    guard !used.indices.contains(where: { used[$0] == pair }) else { continue }
                    used[i - 2] = pair
                    let key = 0xffff000000000000 | UInt64(pair) << 16 | UInt64(chars[0])
                    add(key, depth: 0, weight: 1 / (1 + 0.09 * Float(i - 2)))
                }
            }
            let count = min(limit, 32)
            var result = [Hit]()
            result.reserveCapacity(min(count, pool.count))
            for var hit in pool.values {
                let overlap = Float(min(4, hit.agreement - 1))
                hit.score = min(1, (hit.score + 0.65 * hit.related) * (1 + 0.08 * overlap))
                if result.count == count, hit.score < result[count - 1].score { continue }
                // Stable top-k insertion avoids a full sort of the backing pool.
                var j = result.count
                while j > 0 {
                    let prior = result[j - 1]
                    if prior.score > hit.score || (prior.score == hit.score && prior.word < hit.word) { break }
                    j -= 1
                }
                guard j < count else { continue }
                if result.count == count { result.removeLast() }
                result.insert(hit, at: j)
            }
            return result
        }
    }
}
