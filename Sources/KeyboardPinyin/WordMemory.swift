import Accelerate
import Foundation

/// The last-position decoder needs one query per layer. Character keys and
/// values are shared across layers and across overlapping context windows.
/// No K/V cache or string from a client is stored on this shared object.
final class WordMemory: @unchecked Sendable {
    static let width = 128, characters = 8192, terms = 32768, grams = 65536, window = 48
    private static let layerSize = 2 * 128 * 128 + 2 * 128 * 256 + 384
    private static let bank = 28 + 8192 * 2 + 32768 * 8
    private static let local = bank + 8192 * 3 * 132
    private static let layers = local + 65536 * 132
    private static let bias = layers + 4 * layerSize * 4
    private static let head = bias + (terms + characters) * 4
    private static let length = head + (terms + characters) * 132
    private let data: Data
    private let characters: [UInt16: Int]
    private let words: [UInt64: Int]
    private let vocabulary: [UInt64]
    private let lock = NSLock()
    private var graph: BNNSGraph.Context?
    private var scheduled = false

    init(url: URL) throws {
        let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
        let invalid = AssociationModel.Failure.corruptModel
        guard bytes.count == Self.length else { throw invalid }
        var chars = [UInt16: Int](), ids = [UInt64: Int](), terms = [UInt64]()
        try bytes.withUnsafeBytes { b in
            let fmt: [UInt32] = [0x314d4d4b, 128, 48, 8192, 32768, 65536, 4]
            for (i, field) in fmt.enumerated() where b.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self) != field {
                throw invalid
            }
            for i in 0..<Self.characters {
                let c = b.loadUnaligned(fromByteOffset: 28 + 2 * i, as: UInt16.self)
                guard i == 0 ? c == 0 : (0x4e00..<0xa000).contains(c), chars[c] == nil else { throw invalid }
                chars[c] = i
            }
            for i in 0..<Self.terms {
                var w = b.loadUnaligned(fromByteOffset: 28 + 16384 + i * 8, as: UInt64.self)
                guard w > 65535, ids[w] == nil else { throw invalid }
                ids[w] = i
                terms.append(w)
                while w > 0 {
                    guard (0x4e00..<0xa000).contains(w & 65535) else { throw invalid }
                    w >>= 16
                }
            }
            for (offset, count) in [(Self.bank, 8192 * 3), (Self.local, 65536),
                                    (Self.layers, 4 * Self.layerSize + 40960), (Self.head, 40960)] {
                for i in 0..<count {
                    let x = b.loadUnaligned(fromByteOffset: offset + i * 4, as: Float.self)
                    guard x.isFinite, abs(x) <= 128 else { throw invalid }
                }
            }
        }
        data = bytes
        characters = chars
        words = ids
        vocabulary = terms
    }

    /// Run a fixed-shape CPU graph off the keystroke path. The builder owns
    /// its constants. On compiler failures we keep the quantized SIMD path.
    func prepare() {
        guard lock.withLock({ if scheduled { return false }; scheduled = true; return true }) else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in self?.compile() }
    }

    func compile() {
        let weights = data.withUnsafeBytes { b in
            var w = [Float](repeating: 0, count: Self.terms * Self.width)
            for i in 0..<Self.terms {
                let p = Self.head + 40960 * 4 + i * 128
                let s = b.loadUnaligned(fromByteOffset: Self.head + 4 * i, as: Float.self)
                for j in 0..<128 { w[i * 128 + j] = Float(Int8(bitPattern: b[p + j])) * s }
            }
            return w
        }
        guard let projection = try? BNNSGraph.makeContext({ builder in
            let input = builder.argument(name: "hidden", dataType: Float.self, shape: [1, 128])
            let kernel = builder.constant(values: weights, shape: [32768, 128])
            return [input.linear(weight: kernel)]
        }), projection.argumentCount() == 2 else { return }
        lock.withLock { graph = projection; scheduled = true }
    }

    var accelerated: Bool { lock.withLock { graph != nil } }

    private func matrix(_ x: [Float]) -> [Float]? {
        lock.withLock {
            guard let graph else { return nil }
            var values = x
            var output = [Float](repeating: 0, count: Self.terms)
            do {
                let first = graph.argumentPosition(argument: "hidden")
                guard first == 0 || first == 1 else { return nil }
                try values.withUnsafeMutableBufferPointer { input in
                    try output.withUnsafeMutableBufferPointer { result in
                        try graph.executeFunction(arguments: first == 0 ? [input, result] : [result, input])
                    }
                }
                return output
            } catch { self.graph = nil; return nil }
        }
    }

    private static func norm(_ x: [Float]) -> [Float] {
        let mean = x.reduce(0,+) / 128
        let variance = x.reduce(Float(0)) { $0 + ($1 - mean) * ($1 - mean) } / 128
        let scale = 1 / sqrtf(variance + 0.00001)
        return x.map { ($0 - mean) * scale }
    }

    private func encode(_ ids: [Int], bytes b: UnsafeRawBufferPointer) -> [Float] {
        let base = b.baseAddress!
        func add(_ index: Int, _ offset: Int, _ rows: Int, to x: inout [Float]) {
            let scale = b.loadUnaligned(fromByteOffset: offset + index * 4, as: Float.self)
            let p = offset + rows * 4 + 128 * index
            for j in 0..<128 { x[j] += Float(Int8(bitPattern: b[p + j])) * scale }
        }
        var x = [Float](repeating: 0, count: 128)
        add(ids[0] * 3, Self.bank, 24576, to: &x)
        let pair = (ids[0] * 313 + ids[1]) & 65535
        add(pair, Self.local, 65536, to: &x)
        add((pair * 313 + ids[2]) & 65535, Self.local, 65536, to: &x)
        typealias V = SIMD8<Float>
        let n = ids.count
        var keys = [V](repeating: .zero, count: 16 * n), values = keys
        for (i, id) in ids.enumerated() where id > 0 {
            let off = Self.bank + 4 * (id * 3 + 1)
            let start = Self.bank + 24576 * 4 + (id * 3 + 1) * 128
            let ks = b.loadUnaligned(fromByteOffset: off, as: Float.self)
            let vs = b.loadUnaligned(fromByteOffset: off + 4, as: Float.self)
            for k in 0..<16 {
                let p = start + k * 8
                keys[i * 16 + k] = V(b.loadUnaligned(fromByteOffset: p, as: SIMD8<Int8>.self)) * ks
                values[i * 16 + k] = V(b.loadUnaligned(fromByteOffset: p + 128, as: SIMD8<Int8>.self)) * vs
            }
        }
        var cursor = Self.layers
        func linear(_ input: [Float], _ rows: Int, bias: Bool = false) -> [Float] {
            let weights = base.advanced(by: cursor).assumingMemoryBound(to: Float.self)
            let size = input.count
            var output = [Float](repeating: 0, count: rows)
            vDSP_mmul(weights, 1, input, 1, &output, 1,
                        vDSP_Length(rows), 1, vDSP_Length(size))
            cursor += rows * size * 4
            if bias {
                for j in 0..<rows { output[j] += weights[rows * size + j] }
                cursor += rows * 4
            }
            return output
        }
        var weights = [Float](repeating: 0, count: n)
        for _ in 0..<4 {
            let q = linear(Self.norm(x), 128)
            var heads = [V](repeating: .zero, count: 16)
            q.withUnsafeBytes { raw in
                for (h, slope) in [Float(0.025), 0.12, 0.35, 0.8].enumerated() {
                    let start = 4 * h
                    var peak = -Float.infinity
                    for j in 0..<n where ids[j] != 0 {
                        var sum = V.zero
                        for k in start..<(start + 4) {
                            sum.addProduct(raw.loadUnaligned(fromByteOffset: k * 32, as: V.self), keys[j * 16 + k])
                        }
                        weights[j] = sum.sum() * 0.176776695 - slope * Float(j)
                        peak = max(peak, weights[j])
                    }
                    var z: Float = 0
                    for j in 0..<n where ids[j] != 0 {
                        weights[j] = expf(weights[j] - peak)
                        z += weights[j]
                    }
                    for j in 0..<n where ids[j] != 0 {
                        let w = V(repeating: weights[j] / z)
                        for k in start..<(start + 4) { heads[k].addProduct(w, values[j * 16 + k]) }
                    }
                }
            }
            let context = linear(heads.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }, 128)
            for j in x.indices { x[j] += context[j] }
            let ff = linear(Self.norm(x), 256, bias: true).map { max($0, 0) }
            let next = linear(ff, 128, bias: true)
            for j in x.indices { x[j] += next[j] }
        }
        return Self.norm(x)
    }

    struct Prediction {
        let ranked: [(key: UInt64, score: Float)]
        let scores: [Float]
        let hidden: [Float]
    }

    func prediction(after context: String, limit: Int = 32) -> Prediction? {
        var ids = [Int]()
        for s in context.unicodeScalars.suffix(Self.window).reversed() {
            guard (0x4e00..<0xa000).contains(s.value) else { break }
            ids.append(characters[UInt16(s.value)] ?? 0)
        }
        guard ids.count >= 4, ids[0] > 0, limit > 0 else { return nil }
        let hidden = data.withUnsafeBytes { encode(ids, bytes: $0) }
        guard hidden.allSatisfy(\.isFinite) else { return nil }
        // Keep just one owner of the projected buffer when adding bias.
        // Retaining a second reference here forces a full copy on first write.
        var logits: [Float]
        let needsDot: Bool
        if let projection = matrix(hidden) {
            logits = projection
            needsDot = false
        } else {
            prepare()
            logits = [Float](repeating: 0, count: Self.terms)
            needsDot = true
        }
        return data.withUnsafeBytes { b in
            var best = [(index: Int, value: Float)]()
            let k = min(64, limit)
            best.reserveCapacity(k + 1)
            var threshold = -Float.infinity
            for i in 0..<Self.terms {
                if needsDot { logits[i] = Self.dot(i, hidden, b) }
                let v = logits[i] + b.loadUnaligned(fromByteOffset: Self.bias + 4 * i, as: Float.self)
                guard v.isFinite else { return nil }
                logits[i] = v
                if v <= threshold { continue }
                var at = best.count
                while at > 0 && best[at - 1].value < v { at -= 1 }
                best.insert((i, v), at: at)
                if best.count > k { best.removeLast() }
                if best.count == k { threshold = best[k - 1].value }
            }
            return Prediction(ranked: best.map { (vocabulary[$0.index], $0.value) }, scores: logits, hidden: hidden)
        }
    }

    func logit(_ word: UInt64, in prediction: Prediction) -> Float? {
        words[word].map { prediction.scores[$0] }
    }

    func firstCharacter(_ character: UInt16, in prediction: Prediction) -> Float? {
        guard let id = characters[character], id != 0 else { return nil }
        let row = Self.terms + id
        return data.withUnsafeBytes { b in
            Self.dot(row, prediction.hidden, b) + b.loadUnaligned(fromByteOffset: Self.bias + 4 * row, as: Float.self)
        }
    }

    private static func dot(_ i: Int, _ hidden: [Float], _ b: UnsafeRawBufferPointer) -> Float {
        let p = head + 40960 * 4 + i * 128
        var sum = SIMD8<Float>.zero
        hidden.withUnsafeBytes { raw in
            for j in stride(from: 0, to: 128, by: 8) {
                sum.addProduct(SIMD8<Float>(b.loadUnaligned(fromByteOffset: p + j, as: SIMD8<Int8>.self)),
                               raw.loadUnaligned(fromByteOffset: j * 4, as: SIMD8<Float>.self))
            }
        }
        return sum.sum() * b.loadUnaligned(fromByteOffset: head + i * 4, as: Float.self)
    }
}
