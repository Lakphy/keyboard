import Foundation

/// Whole-word retrieval is an idle-time task. Spellings bypass this path.
/// Keep each original single character and protect explicit word completions.
struct WordMixer: Sendable {
    // InitialsIndex.text admits only 2...4 unified Han scalars. For plain
    // Han text each suffix is exactly represented by the low 16*n bits.
    // For other scripts keep String's original Unicode comparison semantics.
    struct Mentions {
        private var endings: [UInt64] = []
        private var plain = true

        init(_ context: String) {
            endings.reserveCapacity(context.utf16.count)
            var rolling: UInt64 = 0
            for s in context.unicodeScalars {
                guard (0x4e00..<0xa000).contains(s.value) else { plain = false; return }
                rolling = (rolling << 16) | UInt64(s.value)
                endings.append(rolling)
            }
        }

        func contains(_ key: UInt64, length: Int, fallback: @autoclosure () -> Bool) -> Bool {
            guard plain else { return fallback() }
            let mask = UInt64.max >> ((4 - length) * 16)
            return endings.contains { $0 & mask == key }
        }
    }

    struct Item {
        let word: String
        let features: SIMD32<Float>
    }
    let memory: WordMemory
    let expanded: ExpandedIndex
    private let weights: [SIMD16<Float>]
    private let bias: SIMD16<Float>
    private let output: SIMD16<Float>
    private let offset: Float

    init(in dir: URL) throws {
        let file = try Data(contentsOf: dir.appending(path:"mix.kbj"))
        guard file.count == 2184, file.prefix(4) == Data("KBJ1".utf8) else { throw AssociationModel.Failure.corruptModel }
        let (values, last) = file.withUnsafeBytes { b in
            ((0..<34).map { b.loadUnaligned(fromByteOffset: 4 + $0 * 64, as: SIMD16<Float>.self) },
             b.loadUnaligned(fromByteOffset: 2180, as: Float.self))
        }
        guard abs(last) <= 128, values.allSatisfy({ row in row.indices.allSatisfy { abs(row[$0]) <= 128 } }) else {
            throw AssociationModel.Failure.corruptModel
        }
        weights = Array(values.prefix(32))
        bias = values[32]
        output = values[33]
        offset = last
        memory = try WordMemory(url: dir.appending(path:"memory.kbm"))
        expanded = try ExpandedIndex(url: dir.appending(path:"expanded.kbx"))
    }

    static func pool(_ row: [String], after context: String, evidence: AssociationModel.Evidence,
                     model: ContextModel, workspace: ContextWorkspace, language: AssociationModel,
                     memory: WordMemory, expanded: ExpandedIndex) -> [Item] {
        guard row.count >= 2, let state = workspace.state(after: context, model: model, minimum: 4),
              let forecast = memory.prediction(after: context) else { return [] }
        let history = AssociationModel.history(context)
        let logits = model.logits(state)
        guard logits.count == ContextModel.total else { return [] }
        var legacy = [Int]()
        legacy.reserveCapacity(17)
        for i in ContextModel.count..<ContextModel.total {
            if legacy.count == 16 && logits[i] <= logits[legacy[15]] { continue }
            var at = legacy.count
            while at > 0 && logits[legacy[at - 1]] < logits[i] { at -= 1 }
            legacy.insert(i, at: at)
            if legacy.count == 17 { legacy.removeLast() }
        }
        let hits = expanded.suggestions(after: context, limit: 16)
        var candidates = [UInt64](), seen = Set<UInt64>()
        func add(_ key: UInt64) {
            if key > 65535, seen.insert(key).inserted { candidates.append(key) }
        }
        for word in row where (2...4).contains(word.utf16.count) { add(AssociationModel.history(word)) }
        for hit in hits { add(hit.word) }
        for id in legacy { add(AssociationModel.history(model.term(id))) }
        for item in forecast.ranked { add(item.key) }
        let written = language.written?.collocations(after: history, allowPair: true)
        var pool = [Item]()
        pool.reserveCapacity(candidates.count)
        let mentions = Mentions(context)
        let peak = forecast.ranked.first?.score ?? 0
        let length = Float(min(48, context.utf16.count))
        func logSupport(_ p: Float) -> Float { log1pf(max(0, p) * 1000) }
        for key in candidates {
            let n = 4 - (key.leadingZeroBitCount >> 4)
            guard let word = InitialsIndex.text(key, length: n) else { continue }
            let rank = row.firstIndex(of: word)
            if rank == nil && (context.hasSuffix(word) || word.utf16.contains(where: ContinuationFusion.blocked.contains)) {
                continue
            }
            let e = hits.firstIndex { $0.word == key }
            let hit = e.map { hits[$0] }
            let first = UInt16(key >> (16 * (n - 1)))
            let score = memory.logit(key, in: forecast)
            let cls = model.termID(word)
            let topical = evidence.topics?[key]
            let neighbor = evidence.neighbors?.first { $0.key == key }
            let gain = language.gain(history: history, next: key, length: n)
            let old = cls.map { logits[$0] }
            let f = SIMD32<Float>(
                Float(rank ?? 10) / 10, rank == nil ? 0 : 1, 1 / Float(1 + (rank ?? 15)), Float(n) / 4,
                (score ?? -6) / 8, score == nil ? 0 : 1, ((score ?? -6) - peak) / 8, Float(peak) / 8,
                (memory.firstCharacter(first, in: forecast) ?? -6) / 8,
                (old ?? -6) / 8, old == nil ? 0 : 1, logits[model.id(first)] / 8,
                logSupport(hit?.score ?? 0) / 5, Float(hit?.depth ?? 0) / 4, log1pf(Float(hit?.support ?? 0)) / 8,
                Float(hit?.agreement ?? 0) / 5, logSupport(hit?.terminal ?? 0) / 5, logSupport(hit?.chat ?? 0) / 5,
                logSupport(hit?.article ?? 0) / 5, logSupport(hit?.related ?? 0) / 5,
                Float(e ?? 18) / 18, logSupport(Float(topical?.adjacent ?? 0)) / 5,
                logSupport(Float(topical?.related ?? 0)) / 5, logSupport(Float(evidence.links?[key] ?? 0)) / 5,
                logSupport(Float(written?[key] ?? 0)) / 5, (neighbor?.lift ?? 0) / 6,
                Float(language.prior(key, length: n)) / 8, Float(gain) / 8,
                Float(gain - language.gain(history: 0, next: key, length: n)) / 5,
                mentions.contains(key, length: n, fallback: context.contains(word)) ? 1 : 0,
                length / 24, Float(evidence.familiarity ?? 0) / 12
            )
            if f.indices.allSatisfy({ f[$0].isFinite }) { pool.append(Item(word: word, features: f)) }
        }
        return pool
    }

    func score(_ item: Item) -> Float {
        var h = bias
        for i in 0..<32 { h.addProduct(weights[i], SIMD16(repeating: item.features[i])) }
        h.replace(with: SIMD16<Float>.zero, where: h .< SIMD16(repeating: 0))
        return (h * output).sum() + offset
    }

    func combine(_ row: inout [String], pool: [Item], familiar: ContinuationMemory.Familiar? = nil,
                 topics: [String: Float] = [:], protect: Bool = true) {
        guard row.count >= 5, !pool.isEmpty else { return }
        var scores = [String: Float](minimumCapacity: pool.count)
        for item in pool {
            let boost = familiar?.boost(AssociationModel.history(item.word), mentioned: item.features[29] != 0) ?? 0
            // Apply the stronger of the generic frequency and topic priors.
            // Counting both would count the same historical selection twice.
            let semantic = topics[item.word] ?? 0
            let value = score(item) + max(min(1.6, boost * 0.65), semantic * 0.85)
            if value.isFinite { scores[item.word] = value }
        }
        let slots = row.indices.filter { $0 >= 2 && scores[row[$0]] != nil }
        guard !slots.isEmpty else { return }
        var original = slots.map { row[$0] }
        var incoming = pool.filter { !row.contains($0.word) && scores[$0.word] != nil }
        incoming.sort {
            let a = scores[$0.word]!, b = scores[$1.word]!
            return a == b ? $0.word < $1.word : a > b
        }
        for next in incoming.prefix(3) {
            guard let weak = original.indices.min(by: { scores[original[$0]]! < scores[original[$1]]! }),
                  scores[next.word]! > scores[original[weak]]! + 0.40 else { break }
            original[weak] = next.word
        }
        let sorted = original.enumerated().sorted {
            let a = scores[$0.element]!, b = scores[$1.element]!
            return a == b ? $0.offset < $1.offset : a > b
        }
        for (slot, item) in zip(slots, sorted) { row[slot] = item.element }

        // Move a confident winner through word slots only. Never displace
        // a single character, a dictionary stem, or an explicit preference.
        guard !protect, let first = scores[row[0]], topics[row[0]] == nil,
              (familiar?.strength(AssociationModel.history(row[0])) ?? 0) < 1.45 else { return }
        let movable = row.indices.filter { scores[row[$0]] != nil }
        guard let best = movable.max(by: { scores[row[$0]]! < scores[row[$1]]! }),
              scores[row[best]]! > first + 0.40 else { return }
        var promoted = row[best]
        for slot in movable {
            swap(&promoted, &row[slot])
            if slot == best { break }
        }
    }
}
