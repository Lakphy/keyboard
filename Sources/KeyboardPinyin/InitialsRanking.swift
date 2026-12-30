import Foundation

extension Lexicon {
    // This namespace cannot occur in ordinary spellings. Older dictionaries
    // simply return no matches and retain their original shortlist.
    static let initialsPrefix = "\u{1}"
    static let compoundPrefix = "\u{2}"
    static let readingPrefix = "\u{3}"

    /// Prefix hints must have a reading of their own. Checking the entire term
    /// handles heteronyms without guessing from an isolated first character.
    func startsWithInitial(_ word: String, _ initial: UInt8) -> Bool {
        guard (6...12).contains(word.utf8.count) else { return false }
        let key = Array((Self.readingPrefix + word).utf8)
        return matches(key[...], hash: key.reduce(Self.seed, Self.step), boundaries: 1,
                       limit: 8, isFinal: true).contains { $0.text.utf8.first == initial }
    }

    static func initialsPartition(_ word: String) -> Int {
        Int(word.unicodeScalars.last?.value ?? 0) & 63
    }

    func compoundEvidence(_ letters: [UInt8], history: UInt64) -> [String: Double] {
        var result = [String: Double]()
        var tail = ""
        for depth in 1...4 {
            let value = UInt32((history >> ((depth - 1) * 16)) & 65535)
            guard value != 0, let scalar = Unicode.Scalar(value) else { break }
            tail = String(scalar) + tail
            let key = Array((Self.compoundPrefix + tail).utf8) + letters
            let list = matches(key[...], hash: key.reduce(Self.seed, Self.step), boundaries: 0,
                               limit: 12, isFinal: true)
            for word in list {
                let weight = log1p(Double(word.frequency))
                let strength = depth == 1 ? weight * (history > 65535 ? 0.65 : 0.90)
                    : min(12, 2 + 1.25 * weight + Double(depth - 2))
                result[word.text] = max(strength, result[word.text] ?? 0)
            }
        }
        return result
    }

    func secondaryInitials(_ letters: [UInt8], after context: String, history: UInt64,
                           model: AssociationModel) -> [String] {
        var cues = [UInt64: Double]()
        for (text, gain) in compoundEvidence(letters, history: history) where gain >= 4 {
            cues[AssociationModel.history(text)] = gain
        }
        InitialsDomains.boost(&cues, history: history, predicate: 0)
        guard let index = model.initials else { return [] }
        var choice: String?
        var best = -Double.infinity
        index.forEachMatch(letters, after: context) { word, _ in
            let contextual = word.prior + word.lift
            let cue = cues[word.word]
            guard cue != nil || (word.lift >= 3.5 && contextual >= 14) else { return }
            let value = (cue ?? 0) + Double(contextual)
            if value > best, let text = InitialsIndex.text(word.word, length: letters.count) {
                best = value
                choice = text
            }
        }
        return choice.map { [$0] } ?? []
    }

    // The offline ranker uses these same inputs and the same shortlist.
    static func directHints(count: Int, history: UInt64, predicate: UInt64,
                            model: AssociationModel) -> [String: Double] {
        let hints = model.suggestions(history, limit: 16)
        var direct = [String: Double]()
        for (i, hint) in hints.enumerated() where hint.text.utf8.count == 3 * count {
            let value = [1.0, 2.1, 4.7, 15.0][hint.source]
            direct[hint.text] = value / (1 + Double(i) * 0.09)
        }
        if predicate != 0 {
            for (i, hint) in model.suggestions(predicate, limit: 12).enumerated()
                where hint.text.utf8.count == 3 * count {
                let weight = [0.6, 1.5, 4, 12][hint.source] / (1 + Double(i) * 0.08)
                direct[hint.text] = max(direct[hint.text] ?? 0, weight)
            }
        }
        return direct
    }

    static func initialCues(direct: [String: Double], compounds: [String: Double],
                            history: UInt64, predicate: UInt64,
                            sentencePrior: (key: UInt64, weight: Double)? = nil) -> [UInt64: Double] {
        var cues = [UInt64: Double]()
        for (term, gain) in direct { cues[AssociationModel.history(term)] = gain }
        for (term, gain) in compounds {
            let key = AssociationModel.history(term)
            cues[key] = max(cues[key] ?? 0, gain)
        }
        InitialsDomains.boost(&cues, history: history, predicate: predicate)
        if let sentencePrior {
            cues[sentencePrior.key, default: 0] += sentencePrior.weight
        }
        return cues
    }

    /// Rerank a whole row of competing initials. No candidate is synthesized:
    /// its complete spelling and syllable boundaries must exist in the index.
    func rankInitials(_ letters: [UInt8], words: [Word], after context: String, history: UInt64,
                      model: AssociationModel, minimumScore: Double? = nil,
                      sentencePrior: (key: UInt64, weight: Double)? = nil,
                      cachedEvidence: [UInt64: Double]? = nil,
                      familiar: InitialsIndex.FamiliarMatches? = nil) -> [String] {
        let count = letters.count
        let mask = (UInt64(1) << count) - 1
        let length = min(count, 4)
        let semantic = count <= 4 ? (cachedEvidence ?? model.abbreviationEvidence(after: context)) : [:]
        let compounds = compoundEvidence(letters, history: history)
        let predicate = AssociationModel.predicate(before: history, context: context)
        let direct = Self.directHints(count: count, history: history, predicate: predicate, model: model)
        if let index = model.initials, count <= 4 {
            let cues = Self.initialCues(direct: direct, compounds: compounds, history: history,
                                        predicate: predicate, sentencePrior: sentencePrior)
            let expand = minimumScore == nil && sentencePrior == nil && history >> 48 != 0
                && index.grammar?.hasTopics == true
            var top = index.shortlist(letters, after: context, cues: cues, semantic: semantic,
                                      predicate: predicate, model: model, expand: expand, familiar: familiar)
            if let minimumScore, (top.first?.score ?? 0) < minimumScore { return [] }
            // Thresholded requests belong to the sentence decoder, a learned
            // spelling or a competing single syllable. Keep their existing order.
            if minimumScore == nil && sentencePrior == nil {
                InitialsRanker.promote(&top, neural: index.neural, history: history, length: count)
                index.grammar?.promote(&top, after: context, history: history, length: count)
                if expand {
                    index.grammar?.refine(&top, after: context, history: history, length: count, expert: index.expert)
                }
            }
            let row = top.compactMap { InitialsIndex.text($0.key, length: count) }
            if !row.isEmpty || minimumScore != nil { return row }
        }
        var top = [(text: String, score: Double)]()
        top.reserveCapacity(10)
        func consider(_ word: Word, rare: Bool) {
            guard word.match == .short, word.boundaries == mask, word.text.utf8.count == 3 * count else { return }
            let prefix = count <= 4 ? AssociationModel.history(word.text)
                : AssociationModel.history(String(word.text.unicodeScalars.prefix(4)))
            guard prefix >> (16 * (length - 1)) != 0 else { return }
            let cue = max(direct[word.text] ?? 0, compounds[word.text] ?? 0)
            let link = semantic[prefix] ?? 0
            if rare && max(cue, link) < 1 { return }
            // A chat corpus assigns much higher probability to conversational
            // phrases than to written terms. Subtract each word's own internal
            // transitions to isolate evidence across the actual input boundary.
            let intrinsic = model.gain(history: 0, next: prefix, length: length)
            let contextual = model.gain(history: history, next: prefix, length: length)
            var crossing = max(-2, min(8, contextual - intrinsic))
            if predicate != 0 {
                let previous = model.gain(history: predicate, next: prefix, length: length) - intrinsic
                crossing = max(crossing, min(7, previous - 0.5))
            }
            let language = model.prior(prefix, length: length) + intrinsic
            let evidence = max(cue, link) + min(cue, link) * 0.2
            let score = 0.65 * log(Double(max(1, word.frequency)))
                + 0.75 * crossing + 0.12 * language + evidence
            guard top.count < 9 || score > top[8].score else { return }
            let placement = top.firstIndex { $0.score < score } ?? top.count
            top.insert((word.text, score), at: placement)
            if top.count > 9 { top.removeLast() }
        }
        for word in words { consider(word, rare: false) }
        if words.count >= 80 {
            // Most keys have hundreds of uncommon readings but only a handful
            // of plausible continuations. Probe just their final-Hanzi buckets.
            var buckets: UInt64 = 0
            for word in direct.keys { buckets |= 1 << Self.initialsPartition(word) }
            for word in compounds.keys { buckets |= 1 << Self.initialsPartition(word) }
            for (key, value) in semantic where value >= 1 && key >> (16 * count) == 0
                && key >> (16 * (count - 1)) != 0 {
                buckets |= 1 << (key & 63)
            }
            var key = Array(Self.initialsPrefix.utf8) + letters
            let hash = key.reduce(Self.seed, Self.step)
            key.append(0)
            while buckets != 0 {
                let suffix = UInt8(33 + buckets.trailingZeroBitCount)
                buckets &= buckets - 1
                key[key.count - 1] = suffix
                let tail = matches(key[...], hash: Self.step(hash, suffix), boundaries: mask,
                                   limit: 1_024, isFinal: true)
                for word in tail { consider(word, rare: true) }
            }
        }
        return top.map(\.text)
    }
}
