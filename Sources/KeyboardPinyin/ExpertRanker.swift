import Foundation

/// KBE2 caches short-context hidden states from a character language model.
/// Only verified equal-length spellings enter this scorer. One projected row
/// per character is enough, and the softmax normalizer comes from the teacher.
struct ExpertRanker: Sendable {
    private static let width = 448
    private static let stride = width + 8
    private static let compactStride = 64 + 4
    private static let directory = 20 + (0xa000 - 0x4e00) * 2
    private static let keysOffset = directory + 65537 * 4
    private let file: Data
    private let count, pairs, stateBase, outputBase, compactBase, labelBase: Int

    init(url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= Self.keysOffset else { throw AssociationModel.Failure.corruptModel }
        let info = data.withUnsafeBytes { b in
            (0..<5).map { Int(b.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)) }
        }
        let n = info[1], p = info[2]
        let start = Self.keysOffset + 8 * p
        let compact = start + (2 * n + p + 1) * Self.stride
        let labels = compact + (n + p + 1) * 3 * Self.compactStride
        guard info[0] == 0x3245424b, info[3] == Self.width, (1...21000).contains(n),
              (1...2097152).contains(p), (1...65536).contains(info[4]),
              labels + n * Self.compactStride + info[4] == data.count,
              data.withUnsafeBytes({ bytes in
                  bytes.loadUnaligned(fromByteOffset: Self.directory, as: UInt32.self) == 0 &&
                  bytes.loadUnaligned(fromByteOffset: Self.keysOffset - 4, as: UInt32.self) == p
              }) else { throw AssociationModel.Failure.corruptModel }
        count = n
        pairs = p
        stateBase = start
        outputBase = start + (1 + n + p) * Self.stride
        compactBase = compact
        labelBase = labels
        file = data
    }

    @inline(__always)
    private func letter(_ unit: UInt16, _ b: UnsafeRawBufferPointer) -> Int? {
        guard (0x4e00..<0xa000).contains(unit) else { return nil }
        let pos = 20 + (Int(unit) - 0x4e00) * 2
        let i = Int(b.loadUnaligned(fromByteOffset: pos, as: UInt16.self))
        return i > 0 && i <= count ? i : nil
    }

    private func state(_ key: UInt64, _ b: UnsafeRawBufferPointer) -> Int? {
        if key == 0 { return stateBase }
        var x = key & 0xffff_ffff_ffff
        while x > 65535 {
            let p = Self.directory + 4 * Int((x &* 0x9e3779b97f4a7c15) >> 48)
            let lo = Int(b.loadUnaligned(fromByteOffset: p, as: UInt32.self))
            let hi = Int(b.loadUnaligned(fromByteOffset: p + 4, as: UInt32.self))
            guard lo <= hi, hi <= pairs, hi - lo <= 32 else { return nil }
            for i in lo..<hi {
                if b.loadUnaligned(fromByteOffset: Self.keysOffset + i * 8, as: UInt64.self) == x {
                    return stateBase + (count + i + 1) * Self.stride
                }
            }
            x &= x > UInt32.max ? 0xffff_ffff : 0xffff
        }
        guard let i = letter(UInt16(x), b) else { return nil }
        return stateBase + i * Self.stride
    }

    /// Widen before accumulation. Integer products fit in 16 bits, the entire
    /// dot product fits in 32 bits even for a fully saturated malformed row.
    @inline(__always)
    private func logit(_ state: Int, _ id: Int, _ b: UnsafeRawBufferPointer) -> Float? {
        let output = outputBase + (id - 1) * Self.stride
        let a = b.loadUnaligned(fromByteOffset: state, as: Float.self)
        let z = b.loadUnaligned(fromByteOffset: state + 4, as: Float.self)
        let w = b.loadUnaligned(fromByteOffset: output, as: Float.self)
        guard a > 0, a <= 1, w > 0, w <= 1, abs(z) <= 128 else { return nil }
        var sum = SIMD16<Int32>.zero
        for i in Swift.stride(from: 8, to: Self.stride, by: 16) {
            let x = b.loadUnaligned(fromByteOffset: state + i, as: SIMD16<Int8>.self)
            let y = b.loadUnaligned(fromByteOffset: output + i, as: SIMD16<Int8>.self)
            let r = SIMD16<Int16>(truncatingIfNeeded: x) &* SIMD16<Int16>(truncatingIfNeeded: y)
            sum &+= SIMD16<Int32>(truncatingIfNeeded: r)
        }
        let value = Float(sum.wrappedSum()) * a * w - z
        guard value >= -80, value <= 0.5 else { return nil }
        return value
    }

    // Four short vectors avoid scalarization of Swift SIMD64<Int8> to
    // Float conversions. Keep the accumulator on the stack for all words.
    private struct Projection {
        var a = SIMD16<Float>.zero, b = SIMD16<Float>.zero
        var c = SIMD16<Float>.zero, d = SIMD16<Float>.zero

        @inline(__always)
        mutating func add(_ other: Projection, scale: Float) {
            a += other.a * scale
            b += other.b * scale
            c += other.c * scale
            d += other.d * scale
        }

        @inline(__always)
        func dot(_ other: Projection) -> Float {
            let first = a * other.a + b * other.b
            let last = c * other.c + d * other.d
            return (first + last).sum()
        }
    }

    @inline(__always)
    private func compact(_ offset: Int, _ b: UnsafeRawBufferPointer) -> Projection {
        let scale = b.loadUnaligned(fromByteOffset: offset, as: Float.self)
        guard scale > 0, scale <= 1 else { return Projection() }
        @inline(__always)
        func part(_ i: Int) -> SIMD16<Float> {
            let bytes = b.loadUnaligned(fromByteOffset: offset + 4 + i, as: SIMD16<Int8>.self)
            return SIMD16<Float>(SIMD16<Int32>(truncatingIfNeeded: bytes)) * scale
        }
        return Projection(a: part(0), b: part(16), c: part(32), d: part(48))
    }

    /// Reduced-rank prediction of the longer-context change in the teacher's
    /// hidden state. The most recent branch overlaps the exact suffix lookup
    /// and is shrunk towards zero. Older states share a single projection.
    private func residual(_ context: String, _ b: UnsafeRawBufferPointer) -> Projection {
        let window = context.unicodeScalars.suffix(16)
        var depth = window.count
        var history: UInt64 = 0
        var recent = Projection(), older = Projection()
        var count = 0
        for scalar in window {
            depth -= 1
            guard (0x4e00..<0xa000).contains(scalar.value) else {
                history = 0
                older = Projection()
                recent = Projection()
                count = 0
                continue
            }
            history = history << 16 | UInt64(scalar.value)
            guard depth < 14, let offset = state(history, b) else { continue }
            let index = 3 * ((offset - stateBase) / Self.stride) + min(2, depth)
            let value = compact(compactBase + index * Self.compactStride, b)
            if depth >= 2 {
                older.add(value, scale: 1)
                count += 1
            } else {
                recent.add(value, scale: depth == 0 ? 0.5 : 1)
            }
        }
        guard count > 0 else { return Projection() }
        recent.add(older, scale: 1 / Float(count))
        return recent
    }

    /// Only the first two characters are compared. For each one subtract
    /// log P(char | word prefix) to avoid counting word popularity twice.
    func adjustments(_ row: [InitialsRanker.Entry], after context: String, history: UInt64,
                     length: Int) -> SIMD16<Float> {
        guard (2...4).contains(length), (2...16).contains(row.count),
              history >> 48 != 0, row[0].cue < 6.5 else { return .zero }
        return file.withUnsafeBytes { b -> SIMD16<Float> in
            guard let current = state(history, b) else { return .zero }
            let hidden = residual(context, b)
            var values = SIMD16<Float>.zero
            var adjustments = SIMD16<Float>.zero
            var valid: UInt16 = 0
            for i in row.indices {
                let word = row[i].key
                let first = UInt16(truncatingIfNeeded: word >> (16 * (length - 1)))
                let second = UInt16(truncatingIfNeeded: word >> (16 * (length - 2)))
                guard let lead = letter(first, b), let tail = letter(second, b),
                      let a = logit(current, lead, b), let prior = logit(stateBase, lead, b),
                      let secondRow = state((history << 16) | UInt64(first), b)
                else { continue }
                let simple = stateBase + lead * Self.stride
                var delta = a - prior
                if simple != secondRow {
                    guard let after = logit(secondRow, tail, b), let before = logit(simple, tail, b) else { continue }
                    delta += after - before
                }
                adjustments[i] = hidden.dot(compact(labelBase + (lead - 1) * Self.compactStride, b))
                values[i] = delta
                valid |= 1 << i
            }
            // No moving an unknown winner or scoring just one of its rivals.
            guard valid & 1 != 0, valid.nonzeroBitCount >= 2 else { return .zero }
            let center = adjustments.sum() / Float(valid.nonzeroBitCount)
            for i in row.indices where valid & (1 << i) != 0 {
                values[i] = max(-2, min(2, values[i] + adjustments[i] - center))
            }
            return values
        }
    }
}
