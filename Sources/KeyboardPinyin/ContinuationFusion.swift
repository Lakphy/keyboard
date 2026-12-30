import Foundation

/// One feature extractor shared by training and the idle prediction path.
/// Expansion is bounded by existing lexical indexes. A projection for a
/// retrieved term costs one dot product, independent of the vocabulary size.
enum ContinuationFusion {
    struct Choice {
        let word: String
        let rank: Int
        let primaryPool: Bool
        let features: SIMD32<Float>
        let additional: SIMD16<Float>
    }

    static let blocked = Set("艹肏屌妓嫖淫奸婊逼屎尿滚操杀死贱傻蠢癌".utf16)

    static func choices(_ row: [String], after context: String, association: AssociationModel,
                        model: ContextModel, workspace: ContextWorkspace,
                        evidence: AssociationModel.Evidence? = nil, recall: RecallIndex? = nil,
                        familiar: ContinuationMemory.Familiar? = nil, training: Bool = false) -> [Choice] {
        let history = AssociationModel.history(context)
        guard row.count >= 2, history >> 48 != 0,
              let state = workspace.state(after: context, model: model, minimum: 4) else { return [] }
        let topics = evidence?.topics ?? association.predictionSignals(after: context)
        let written = association.written?.collocations(after: history, allowPair: true) ?? [:]
        let links = evidence?.links ?? association.links?.evidence(after: context) ?? [:]
        let neighbors = evidence?.neighbors ?? association.initials?.neighbors(after: context) ?? []
        let terms = evidence?.suggestions ?? association.suggestions(history, limit: 12)
        let familiarity = evidence?.familiarity ?? association.prior(history, length: 4) + association.gain(history: 0, next: history, length: 4)
        var proposals = [UInt64: Double](minimumCapacity: topics.count + links.count + written.count + 48)
        for (key, hit) in topics where key > 65535 {
            proposals[key] = hit.adjacent + hit.related * 0.55
        }
        for (key, value) in links where key > 65535 { proposals[key, default: 0] += value }
        for (key, value) in written where key > 65535 { proposals[key, default: 0] += value }
        for (i, term) in neighbors.prefix(6).enumerated() where term.lift >= 1.6 {
            proposals[term.key, default: 0] += 0.08 / Double(1 + i)
        }
        // Keep the general model's retrieval pool intact. The broader
        // estimates must earn a slot without changing the original cutoff.
        var words = Array(row.prefix(9))
        words.reserveCapacity(24)
        for w in words { proposals[AssociationModel.history(w)] = nil }
        func append(_ key: UInt64) {
            let n = 4 - (key.leadingZeroBitCount >> 4)
            guard (history & (UInt64.max >> ((4 - n) * 16))) != key,
                  let word = InitialsIndex.text(key, length: n), !word.utf16.contains(where: blocked.contains) else { return }
            words.append(word)
        }
        func strongest(_ map: [UInt64: Double]) -> [(key: UInt64, value: Double)] {
            map.filter { $0.value > 0.001 }.sorted {
                $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key
            }
        }
        // Offline training uses the full pool to learn the second scorer.
        if !training {
            for item in strongest(proposals).prefix(12) {
                append(item.key)
                if words.count == 18 { break }
            }
        }
        let original = words.count
        let alternatives = recall?.evidence(after: context) ?? [:]
        // Accumulate in double so hash iteration cannot round a feature
        // differently at Float precision.
        var total = SIMD2<Double>.zero
        for (term, hint) in alternatives where term > 65535 {
            total += SIMD2<Double>(hint.direct)
            proposals[term, default: 0] += Double(hint.merit)
        }
        let register = SIMD2<Float>(total)
        if recall != nil {
            for w in words { proposals[AssociationModel.history(w)] = nil }
            if !training {
                // A common last character alone cannot introduce a word.
                // Require agreement of the literal pair and skipped evidence,
                // or a local confirmation of another supported proposal.
                proposals = proposals.filter { key, _ in
                    if let a = alternatives[key], a.hits > 0, a.direct.max() > 0.001 { return true }
                    return (familiar?.strength(key) ?? 0) >= 0.6
                }
            }
            for item in strongest(proposals).prefix(24) {
                append(item.key)
                if words.count == 24 { break }
            }
        }
        // One rolling Hanzi window per offset replaces two Unicode substring
        // searches for every candidate. Unknown separators reset the window.
        var recent = [UInt64]()
        recent.reserveCapacity(min(48, context.utf8.count / 3))
        var rolling: UInt64 = 0
        for scalar in context.unicodeScalars.suffix(48) {
            rolling = (0x4e00..<0xa000).contains(scalar.value) ? (rolling << 16) | UInt64(scalar.value) : 0
            recent.append(rolling)
        }
        let length = Float(min(12, recent.count))
        let fullLength = Float(recent.count)
        let leader = words[0].utf16.first
        var results = [Choice]()
        results.reserveCapacity(words.count)
        for (i, word) in words.enumerated() {
            let n = word.utf16.count
            guard (1...4).contains(n), word.utf8.count == n * 3 else { return [] }
            let key = AssociationModel.history(word)
            let first = key >> ((n - 1) * 16)
            guard first > 0 else { return [] }
            let neighbor = neighbors.first { $0.key == key }
            let hint = terms.firstIndex { $0.text == word }
            let prior = association.prior(key, length: n)
            let gain = association.gain(history: history, next: key, length: n)
            let alone = association.gain(history: 0, next: key, length: n)
            let start = association.gain(history: history, next: first, length: 1)
            let id = model.id(UInt16(first))
            let char = id == 0 ? -6 : model.score(id, state)
            let wid = model.termID(word)
            let term = wid.map { model.score($0, state) } ?? -6
            let rank = i < row.count ? i : 9
            let lexical = topics[key]
            let mask = UInt64.max >> ((4 - n) * 16)
            func evidence(_ v: Double?) -> Float { Float(log1p(500 * (v ?? 0))) }
            let f = SIMD32<Float>(
                Float(rank), rank == 0 ? 1 : 0, rank < 9 ? 1 : 0, 1 / Float(rank + 1),
                Float(n), n == 1 ? 1 : 0, n > 2 ? 1 : 0, Float(familiarity),
                evidence(lexical?.adjacent), evidence(lexical?.related), evidence(links[key]), evidence(written[key]),
                neighbor?.lift ?? 0, neighbor?.value ?? 0, neighbor == nil ? 0 : 1, hint.map { Float(terms[$0].source) } ?? 0,
                Float(prior), Float(gain), Float(gain - alone), Float(start),
                char, term, wid == nil ? 0 : 1, Float(association.prior(first, length: 1)),
                length, (history & mask) == key ? 1 : 0, recent.contains(where: { ($0 & mask) == key }) ? 1 : 0, word.utf16.first == leader ? 1 : 0,
                hint.map { 1 / Float(1 + $0) } ?? 0, Float(terms.first?.source ?? 0),
                Float(words[0].utf16.count), Float(row.count)
            )
            var more = SIMD16<Float>.zero
            if recall != nil {
                let a = alternatives[key] ?? .init()
                let scores = SIMD8<Float>(a.direct[0], a.direct[1], a.backoff[0], a.backoff[1],
                                          a.skipped[0], a.skipped[1], register[0], register[1])
                for j in scores.indices { more[j] = log1pf(500 * scores[j]) }
                more[8] = a.hits
                more[9] = Float(i)
                more[10] = Float(hint ?? 12)
                more[11] = Float(terms.first?.text.utf16.count ?? 0)
                more[12] = fullLength
                more[13] = Float(words.count)
                more[14] = Float(links.count)
                more[15] = Float(topics.count)
            }
            results.append(Choice(word: word, rank: rank, primaryPool: i < original, features: f, additional: more))
        }
        return results
    }
}

/// KBF3 packs a boundary-sensitive second opinion and a general scorer.
/// Unpersonalized requests preserve the general model's first seven slots.
struct ContinuationScorer: Sendable {
    struct Head: Sendable {
        let rows: [SIMD16<Float>]
        let bias: SIMD16<Float>
        let output: SIMD16<Float>
        let intercept: Float

        init(_ values: ArraySlice<Float>, width: Int) {
            let start = values.startIndex
            rows = (0..<width).map {
                let p = start + $0 * 16
                return SIMD16<Float>(values[p..<(p + 16)])
            }
            let offset = start + width * 16
            bias = SIMD16<Float>(values[offset..<(offset + 16)])
            output = SIMD16<Float>(values[(offset + 16)..<(offset + 32)])
            intercept = values[offset + 32]
        }

        func logit(_ x: SIMD32<Float>, _ extra: SIMD16<Float>) -> Float {
            var h = bias
            for i in 0..<32 { h.addProduct(rows[i], SIMD16(repeating: x[i])) }
            if rows.count > 32 {
                for i in extra.indices { h.addProduct(rows[32 + i], SIMD16(repeating: extra[i])) }
            }
            h.replace(with: SIMD16<Float>(repeating: 0), where: h .< Float(0))
            return (h * output).sum() + intercept
        }
    }

    let primary: Head
    let general: Head?
    let recall: RecallIndex?

    init(url: URL) throws {
        let data = try Data(contentsOf: url)
        let count: Int
        switch String(decoding: data.prefix(4), as: UTF8.self) {
        case "KBF1": count = 545
        case "KBF2": count = 801
        case "KBF3": count = 801 + 545
        default: throw AssociationModel.Failure.corruptModel
        }
        guard data.count == 4 + count * 4 else { throw AssociationModel.Failure.corruptModel }
        let values = data.withUnsafeBytes { bytes in
            (0..<count).map { bytes.loadUnaligned(fromByteOffset: 4 + $0 * 4, as: Float.self) }
        }
        guard values.allSatisfy({ $0.isFinite && abs($0) < 100 }) else {
            throw AssociationModel.Failure.corruptModel
        }
        primary = Head(values.prefix(801), width: count == 545 ? 32 : 48)
        general = count > 801 ? Head(values.suffix(545), width: 32) : nil
        recall = count > 545 ? try RecallIndex(url: url.deletingLastPathComponent().appending(path: "recall.kby")) : nil
    }

    /// Score the general pool first. When both learning switches are on, a
    /// familiar term can join only if a corpus index independently proposed it.
    func rerank(_ row: inout [String], choices: [ContinuationFusion.Choice], protect: Bool,
                familiar: ContinuationMemory.Familiar? = nil) {
        guard row.count >= 2, choices.count >= row.count else { return }
        let head = general ?? primary
        var scores = [Float](repeating: -.infinity, count: choices.count)
        var boosts = [Float](repeating: 0, count: choices.count)
        for (i, choice) in choices.enumerated() {
            let x = choice.features
            if let familiar, x[4] > 1, x[25] == 0 {
                boosts[i] = familiar.boost(AssociationModel.history(choice.word), mentioned: x[26] == 1)
            }
            guard choice.primaryPool || boosts[i] > 0 else { continue }
            let score = head.logit(x, choice.additional) - Float(choice.rank) * 0.30 + (x[4] > 1 ? 0.45 : 0)
            guard score.isFinite else { return }
            scores[i] = score + boosts[i]
        }
        if protect || choices[0].features[15] >= 2 { scores[0] = .greatestFiniteMagnitude }
        var selected = Array(row.indices)
        if let new = choices.indices.dropFirst(row.count).max(by: { scores[$0] < scores[$1] }),
           let old = row.indices.dropFirst(3).filter({ choices[$0].features[4] > 1 })
            .min(by: { scores[$0] < scores[$1] }), scores[new] > scores[old] {
            selected[old] = new
        }
        selected.sort { scores[$0] != scores[$1] ? scores[$0] > scores[$1] : $0 < $1 }
        if general != nil, selected.count > 7 {
            // Only a trailing phrase can be replaced. The challenger needs
            // a margin over the displaced term, never just a positive score.
            func boundaryScore(_ i: Int) -> Float {
                let item = choices[i]
                return primary.logit(item.features, item.additional) - Float(item.rank) * 0.18 + boosts[i]
            }
            var outgoing: Int?, lowest = Float.infinity
            for slot in 7..<selected.count where choices[selected[slot]].features[4] > 1 {
                let score = boundaryScore(selected[slot])
                if score < lowest { outgoing = slot; lowest = score }
            }
            if let outgoing {
                var incoming: Int?, threshold = lowest + 0.50
                for i in choices.indices where choices[i].features[4] > 1 {
                    let more = choices[i].additional
                    let supported = more[8] > 0 && max(more[0], more[1]) > 0.40
                    guard (supported || boosts[i] > 0.40), !selected.contains(i) else { continue }
                    let score = boundaryScore(i)
                    if score > threshold { incoming = i; threshold = score }
                }
                if let incoming { selected[outgoing] = incoming }
            }
        }
        row = selected.map { choices[$0].word }
    }
}
