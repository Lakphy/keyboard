import CoreML
import Foundation
import KeyboardCore

// Sixteen-byte identity ties the Core ML projection to the attention table.
// No Core ML work is required in the synchronous key event path.
final class ContextModel: @unchecked Sendable {
    typealias Vector = SIMD8<Float>
    static let count = 4096
    static let total = count + 8192
    private static let width = 96
    private static let hidden = 192
    private static let table = 28 + count * 2
    private static let vectors = table + count * 16
    private static let first = vectors + count * 4 * width
    private static let second = first + (width + 1) * hidden * 4
    private static let projection = second + (hidden + 1) * width * 4
    private static let output = projection + total * 8
    private static let words = output + total * width
    private let data: Data
    private let lookup: [UInt16: Int]
    let vocabulary: [UInt16]
    private let terms: [UInt64]
    private let wordIndex: [UInt64: Int]
    let identity: String
    // A single background load publishes an immutable model. Prediction uses
    // request-local arrays, never a process-wide input or output buffer.
    private let lock = NSLock()
    private var projectionModel: MLModel?
    private var pending: URL?
    private var ready: MLModel? { lock.withLock { projectionModel } }
    var hasCoreML: Bool { ready != nil }

    init(directory: URL) throws {
        let file = try Data(contentsOf: directory.appending(path: "context.kbc"), options: .mappedIfSafe)
        guard file.count == Self.words + 8192 * 8,
              file.prefix(12).elementsEqual([75,66,67,50,96,0,192,0,0,16,48,0]) else {
            throw AssociationModel.Failure.corruptModel
        }
        // Only the scales, feed-forward layers and output calibration are
        // Float32. Reject damaged weights before they reach topic quantization.
        try file.withUnsafeBytes { bytes in
            for range in [Self.table..<Self.vectors, Self.first..<Self.output] {
                for offset in stride(from: range.lowerBound, to: range.upperBound, by: 4) {
                    let weight = bytes.loadUnaligned(fromByteOffset: offset, as: Float.self)
                    guard weight.isFinite, abs(weight) <= 128 else {
                        throw AssociationModel.Failure.corruptModel
                    }
                }
            }
        }
        identity = file[12..<28].map { String(format: "%02x", $0) }.joined()
        let table = file.withUnsafeBytes { p in
            (0..<Self.count).map { p.loadUnaligned(fromByteOffset: 28 + 2 * $0, as: UInt16.self) }
        }
        guard table[0] == 0, Set(table).count == table.count,
              table.dropFirst().allSatisfy({ (0x4e00..<0xa000).contains($0) }) else {
            throw AssociationModel.Failure.corruptModel
        }
        let words = file.withUnsafeBytes { p in
            (0..<8192).map { p.loadUnaligned(fromByteOffset: Self.words + 8 * $0, as: UInt64.self) }
        }
        guard Set(words).count == words.count, words.allSatisfy({ word in
            var key = word
            guard key > 65535 else { return false }
            while key != 0 {
                guard (0x4e00..<0xa000).contains(key & 65535) else { return false }
                key >>= 16
            }
            return true
        }) else { throw AssociationModel.Failure.corruptModel }
        terms = words
        wordIndex = Dictionary(uniqueKeysWithValues: words.enumerated().map { ($1, $0 + Self.count) })
        data = file
        vocabulary = table
        lookup = Dictionary(uniqueKeysWithValues: table.enumerated().map { ($1, $0) })
        pending = directory.appending(path: "Context.mlmodelc")
    }

    // A process used only for short phrases or explicit spellings should
    // never initialize a Core ML graph. The first idle request uses SIMD
    // while the matching projection loads on a utility queue.
    func prepareProjection() {
        let request = lock.withLock {
            defer { pending = nil }
            return pending
        }
        guard let url = request, FileManager.default.fileExists(atPath: url.path) else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let config = MLModelConfiguration()
            config.computeUnits = .cpuOnly
            guard let self, let ml = try? MLModel(contentsOf: url, configuration: config),
                  let meta = ml.modelDescription.metadata[.creatorDefinedKey] as? [String: String],
                  meta["keyboard.context"] == self.identity else { return }
            self.lock.withLock { self.projectionModel = ml }
        }
    }

    func id(_ token: UInt16) -> Int { lookup[token] ?? 0 }

    func termID(_ word: String) -> Int? {
        guard (2...4).contains(word.utf16.count) else { return nil }
        return wordIndex[AssociationModel.history(word)]
    }

    func term(_ index: Int) -> String {
        var key = terms[index - Self.count]
        var units = [UInt16]()
        while key != 0 { units.append(UInt16(truncatingIfNeeded: key)); key >>= 16 }
        return String(decoding: units.reversed(), as: UTF16.self)
    }

    private static func vector(_ p: UnsafeRawBufferPointer, _ offset: Int) -> Vector {
        Vector(p.loadUnaligned(fromByteOffset: offset, as: SIMD8<Int8>.self))
    }

    func embedding(_ token: Int, component: Int) -> [Vector] {
        let index = token * 4 + component
        return data.withUnsafeBytes { p in
            let scale = p.loadUnaligned(fromByteOffset: Self.table + index * 4, as: Float.self)
            return (0..<12).map { Self.vector(p, Self.vectors + index * 96 + $0 * 8) * scale }
        }
    }

    func feedForward(_ x: [Vector]) -> [Vector] {
        data.withUnsafeBytes { p in
            func layer(_ offset: Int, _ input: [Vector], _ rows: Int, relu: Bool) -> [Vector] {
                let stride = input.count * 32
                var y = [Vector](repeating: .zero, count: rows / 8)
                for row in 0..<rows {
                    var sum = Vector.zero
                    for i in input.indices {
                        let w = p.loadUnaligned(fromByteOffset: offset + row * stride + i * 32, as: Vector.self)
                        sum.addProduct(w, input[i])
                    }
                    let bias = p.loadUnaligned(fromByteOffset: offset + rows * stride + row * 4, as: Float.self)
                    let v = sum.sum() + bias
                    y[row / 8][row % 8] = relu ? max(0, v) : v
                }
                return y
            }
            let hidden = layer(Self.first, x, 192, relu: true)
            var output = layer(Self.second, hidden, 96, relu: false)
            for i in x.indices { output[i] += x[i] }
            return output
        }
    }

    func score(_ id: Int, _ hidden: [Vector]) -> Float {
        data.withUnsafeBytes { p in
            var sum = Vector.zero
            for i in hidden.indices {
                sum.addProduct(Self.vector(p, Self.output + id * 96 + i * 8), hidden[i])
            }
            let scale = p.loadUnaligned(fromByteOffset: Self.projection + id * 4, as: Float.self)
            let bias = p.loadUnaligned(fromByteOffset: Self.projection + (id + Self.total) * 4, as: Float.self)
            return sum.sum() * scale + bias
        }
    }

    func logits(_ hidden: [Vector]) -> [Float] {
        if let ml = ready, let x = try? MLMultiArray(shape: [96], dataType: .float32) {
            x.withUnsafeMutableBytes { bytes, _ in hidden.withUnsafeBytes { bytes.copyMemory(from: $0) } }
            if let input = try? MLDictionaryFeatureProvider(dictionary: ["hidden": MLFeatureValue(multiArray: x)]),
               let y = try? ml.prediction(from: input).featureValue(for: "logits")?.multiArrayValue,
               y.dataType == .float32, y.count == Self.total, y.strides.last?.intValue == 1 {
                return y.withUnsafeBytes { Array($0.bindMemory(to: Float.self).prefix(Self.total)) }
            }
        }
        prepareProjection()
        return (0..<Self.total).map { score($0, hidden) }
    }
}

/// One client, one confirmed Hanzi suffix. With a single causal layer and
/// relative position biases, K/V depend only on the token, even after sliding.
final class ContextWorkspace {
    typealias Vector = ContextModel.Vector
    private struct Entry {
        let id: Int
        let key, value: [Vector]
    }
    private var cache = [Entry]()
    private var identity = ""
    private var hidden = [Vector]()
    private(set) var reused = 0

    func reset() {
        cache = []
        hidden = []
        identity = ""
        reused = 0
    }

    func state(after context: String, model: ContextModel, minimum: Int = 13) -> [Vector]? {
        if identity != model.identity { reset(); identity = model.identity }
        var ids = [Int]()
        for s in context.unicodeScalars.suffix(48).reversed() {
            guard (0x4e00..<0xa000).contains(s.value) else { break }
            ids.append(model.id(UInt16(s.value)))
        }
        guard ids.count >= minimum, let last = ids.first, last != 0 else { reset(); return nil }
        ids.reverse()
        var overlap = min(ids.count, cache.count)
        while overlap > 0 && !zip(cache.suffix(overlap), ids).allSatisfy({ $0.id == $1 }) {
            overlap -= 1
        }
        reused = overlap
        if overlap == ids.count, overlap == cache.count { return hidden }
        cache.removeFirst(cache.count - overlap)
        for id in ids.dropFirst(overlap) {
            cache.append(Entry(id: id, key: model.embedding(id, component: 2), value: model.embedding(id, component: 3)))
        }
        let q = model.embedding(last, component: 1)
        var x = model.embedding(last, component: 0)
        var weights = [Float](repeating: 0, count: cache.count)
        for (head, slope) in [Float(0.025), 0.12, 0.35, 0.8].enumerated() {
            let base = head * 3
            var peak = -Float.infinity
            for j in cache.indices {
                var dot = Vector.zero
                for k in base..<(base + 3) { dot.addProduct(q[k], cache[j].key[k]) }
                weights[j] = dot.sum() - slope * Float(cache.count - 1 - j)
                peak = max(peak, weights[j])
            }
            var total: Float = 0
            for j in weights.indices {
                weights[j] = expf(weights[j] - peak)
                total += weights[j]
            }
            guard total > 0, total.isFinite else { reset(); return nil }
            for j in cache.indices {
                let weight = Vector(repeating: weights[j] / total)
                for k in base..<(base + 3) { x[k].addProduct(weight, cache[j].value[k]) }
            }
        }
        hidden = model.feedForward(x)
        return hidden
    }

    // A previously committed homophone is particularly useful with initials.
    // Copy only existing complete candidates, never fragments of the context.
    func rerank(_ row: inout [Candidate], length: Int, after context: String, model: ContextModel) {
        guard row.count > 1, let first = row.first, first.consumed == length, !first.isSupplementary,
              (2...4).contains(first.text.utf16.count) else { return }
        let prefix = context.unicodeScalars.suffix(48).reversed().prefix { (0x4e00..<0xa000).contains($0.value) }
        guard prefix.count >= 4 else { return }
        let recent = String(String.UnicodeScalarView(prefix.dropFirst().reversed()))
        // The score can break a tie only if at least two readings occur
        // in the confirmed prefix. Do not run attention for an empty race.
        let matches = row.indices.prefix(5).filter { i in
            let item = row[i]
            return item.consumed == length && !item.isSupplementary &&
                item.text.utf16.count == first.text.utf16.count && recent.contains(item.text)
        }
        guard let only = matches.first else { return }
        if matches.count == 1 {
            if only > 0 { row.swapAt(0, only) }
            return
        }
        let state = context.utf8.count > 36 ? state(after: context, model: model) : nil
        var winner = 0, best = -Float.infinity
        for i in matches {
            let item = row[i]
            var score = -Float(i)
            if recent.contains(String(context.suffix(1)) + item.text) { score += 5 }
            if let state, let id = model.termID(item.text) {
                score += min(2, max(-2, model.score(id, state) * 0.25))
            }
            if score > best { best = score; winner = i }
        }
        if winner > 0 { row.swapAt(0, winner) }
    }

    func rerank(_ row: inout [String], after context: String, model: ContextModel) {
        guard let state = state(after: context, model: model) else { return }
        let logits = model.logits(state)
        guard logits.count == ContextModel.total, logits.allSatisfy(\.isFinite) else { return }
        // Character and whole-word targets are different conditional distributions.
        // Preserve the balance of the two lists even when a function word dominates.
        let characters = 1..<ContextModel.count
        let terms = ContextModel.count..<ContextModel.total
        guard let char = characters.max(by: { logits[$0] < logits[$1] }),
              let word = terms.max(by: { logits[$0] < logits[$1] }) else { return }
        for words in [true, false] {
            let range = words ? terms : characters
            let best = words ? word : char
            let next = words ? model.term(best) : String(Unicode.Scalar(model.vocabulary[best])!)
            if words, let unit = next.utf16.first {
                let id = model.id(unit)
                guard id > 0, expf(logits[id] - logits[char]) > 0.35 else { continue }
            }
            // Once a positive partial sum reaches the larger threshold,
            // neither insertion nor promotion can succeed.
            let present = row.contains(next)
            let limit: Float = present ? (words ? 4 : 3) : (words ? 20 : 18)
            var mass: Float = 0
            for i in range {
                mass += expf(logits[i] - logits[best])
                if mass >= limit { break }
            }
            guard mass < limit else { continue }
            let slots = row.indices.filter { (row[$0].utf16.count > 1) == words }
            if !present {
                if row.count < 9 { row.append(next) }
                else if let end = slots.last, end >= 5 { row[end] = next }
            }
            if let index = row.firstIndex(of: next), let first = slots.first,
               index > first, mass < (words ? 4 : 3) {
                row.swapAt(index, first)
            }
        }
        // Predict a repeated sequence only if the preceding two characters
        // also agree. A topic mention alone cannot override the leading word.
        let recent = String(context.suffix(48).dropLast())
        let cue = String(context.suffix(2))
        if let i = row.firstIndex(where: { $0.utf16.count > 1 && recent.contains(cue + $0) }), i != 0 {
            row.swapAt(0, i)
        }
    }
}
