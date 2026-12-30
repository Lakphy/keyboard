import Foundation

/// Decode an acyclic graph of word boundaries. No mutable state survives
/// between clients. The engine owns editing, learning and candidate layout.
struct SentenceDecoder {
    let lexicon: Lexicon
    let model: AssociationModel
    let memory: ContinuationMemory?

    struct Route {
        var cost: Double
        var text: String
        var mask: UInt64
        var end: Int
        var head: Word?
    }

    struct Edge {
        var end: Int
        var cost: Double
        var head: Word
    }

    struct Hypothesis: Equatable {
        var text: String
        var history: UInt64
        var cost: Double
        var mask: UInt64
        var complete: Bool
        var lastStart: Int = 0
    }

    // The anchor has zero relative suffix cost. For a nonterminal anchor,
    // these are all inputs to the forward score apart from the unchanged
    // key bytes and model/context checked by SpellingGraph. Other branches
    // depend on the *new* suffix and are always relaxed again.
    struct Anchor: Equatable {
        let start: Int
        let word: String
        let frequency: UInt32
        let boundaries: UInt64
        let match: Word.Match
        let wholeWords: Bool
        let interleaved: Bool
        let shortAlternates: Bool
        let lexicalHints: Bool
        let usesLinks: Bool
        let width: Int
        let incoming: [Hypothesis]
    }

    /// A bounded beam over viable segmentations and homophones. Edge costs
    /// are expressed relative to the cheapest suffix at the same byte offset.
    /// Thus a partial path and a longer one can compete on the same scale.
    func decode(edges: [[Edge]], routes: [Route?], keys: [UInt8], history: UInt64,
                preceding: String, expandTail: Bool, graph: SpellingGraph? = nil) -> [Hypothesis] {
        let n = keys.count
        let allowShortAlternates = n > 4
        var beam = [[Hypothesis]](repeating: [], count: n + 1)
        beam[0] = [Hypothesis(text: "", history: history == 0 ? AssociationModel.beginning : history, cost: 0, mask: 0, complete: true)]
        let hints = history != 0 ? model.suggestions(history, limit: 16) : []
        let single = routes[0]?.end == n
        // A run of fully spelled multi-character words has stronger lexical
        // evidence than a sentence assembled from isolated characters.
        var wholeWords = true
        var cursor = 0
        while cursor < n {
            guard let route = routes[cursor], let head = route.head, head.match == .exact,
                  head.boundaries != 1 else { wholeWords = false; break }
            cursor = route.end
        }
        // Several separated initials make the common local choice much
        // less reliable than the surrounding words. Allow extra word breaks
        // without changing the syllables, requested separators or span.
        let interleaved = expandTail && !single && (7...24).contains(n)
            && hasMixedRuns(keys, routes[0]?.mask ?? 0)
        let width = n > 24 ? 5 : (interleaved ? 10 : 8)
        for start in 0..<n where !beam[start].isEmpty {
            guard let route = routes[start], let anchor = route.head else { return [] }
            // Histories are ordered by cost. Keep the beam broad where
            // ambiguous, but avoid scoring unlikely tails at every edge.
            let frontier = beam[start]
            let gap = frontier.count > 1 ? frontier[1].cost - frontier[0].cost : .infinity
            // Spend the extra histories only where two paths are close.
            // Long strings retain their hard bound even in a tie.
            let ambiguous = gap < 1.5 && (interleaved || anchor.match != .exact)
            let confident = gap >= 4.5 && wholeWords && anchor.frequency >= 4_000
            let active = confident ? min(6, width) : (ambiguous ? width : min(8, width))
            let ceiling = frontier[0].cost + (ambiguous ? 7.5 : 6.5)
            let viable = edges[start].filter { edge in
                if edge.end == route.end { return true }
                guard !single else { return false }
                if interleaved, edge.cost - route.cost <= 12, edge.head.match == .short,
                   edge.head.frequency >= 100, let right = routes[edge.end],
                   (edge.head.boundaries << start) | right.mask == route.mask {
                    return true
                }
                if edge.head.match == .partial && edge.head.boundaries == 1 && anchor.match == .short {
                    return edge.cost - route.cost <= 11
                }
                // Keep a strong mixed word intact. An extremely rare abbreviation
                // can instead represent two common words, e.g. xq + bj.
                if anchor.match == .short && anchor.frequency < 30 && edge.head.match == .short {
                    return edge.head.frequency >= 300 && edge.cost - route.cost <= 11
                }
                if anchor.match == .short && anchor.frequency >= 500 &&
                    (edge.end >= route.end || route.mask & (1 << edge.end) == 0) { return false }
                // A frequent complete word should not be broken into unrelated
                // fragments just because an informal corpus likes the suffix.
                if anchor.match == .exact && anchor.frequency >= 4_000 &&
                    anchor.boundaries != 1 && edge.end < route.end &&
                    (anchor.frequency >= 15_000 || route.mask & (1 << edge.end) == 0) { return false }
                return edge.head.match == .exact && edge.cost - route.cost <= 11
            }.sorted { $0.cost < $1.cost }
            // Near the front of the beam use whole-word collocations as
            // extra evidence, including when the leading reading is ambiguous.
            // Never promote an unseen spelling or change the consumed bytes.
            var keyToSave: Anchor?
            var skipAnchor = false
            let usesLinks = start > 0 && viable.contains(where: { $0.head.boundaries != 1 })
            if let graph, route.end < n, viable.first?.end == route.end,
               viable.first?.cost == route.cost, !viable.dropFirst().contains(where: { $0.end == route.end }),
               beam[route.end].isEmpty {
                let key = Anchor(start: start, word: anchor.text, frequency: anchor.frequency,
                                 boundaries: anchor.boundaries, match: anchor.match,
                                 wholeWords: wholeWords, interleaved: interleaved,
                                 shortAlternates: allowShortAlternates, lexicalHints: n > 9,
                                 usesLinks: usesLinks, width: width, incoming: frontier)
                if let paths = graph.paths(endingAt: route.end, key: key) {
                    beam[route.end] = paths
                    if viable.count == 1 { continue }
                    skipAnchor = true
                } else {
                    keyToSave = key
                }
            }
            let links = usesLinks
                ? frontier.prefix(3).map { model.suggestions($0.history, limit: 8, curatedOnly: true) } : []
            for edge in viable.prefix(3) {
                if skipAnchor && edge.end == route.end { continue }
                let head = edge.head
                let key = keys[start..<edge.end]
                let stem = head.match == .partial && head.boundaries == 1
                // Extra word breaks share the same three-edge budget as
                // ordinary paths. Score fewer weak readings per branch.
                let limit: Int
                if interleaved && head.match == .short && edge.end != route.end { limit = 5 }
                else if start == 0 && history != 0 { limit = 48 }
                else if stem && allowShortAlternates { limit = interleaved ? 16 : 24 }
                else { limit = 14 }
                let options = lexicon.matches(key, hash: key.reduce(Lexicon.seed, Lexicon.step),
                    boundaries: head.boundaries, limit: limit, isFinal: edge.end == n || stem)
                // A user word anywhere on the preferred path is authoritative.
                guard options.contains(where: { $0.text == head.text && $0.frequency == head.frequency }) else {
                    if edge.end == route.end { return [] }
                    continue
                }
                let delta = edge.cost - route.cost
                let compound = wholeWords && head.match == .exact && head.boundaries != 1
                // Homophones with the same spelling share one lookup. The
                // distribution over whole words carries evidence beyond the
                // last three characters retained by the character model.
                let lexicalHints = !single && start > 0 && (head.match == .short ||
                    (head.match == .exact && options.count > 1 && n > 9))
                    ? model.initials?.wordLifts(key, head: head, options: options,
                                                after: preceding + beam[start][0].text) : nil
                var intrinsicHead: Double?
                for word in options where word.match == head.match && word.boundaries == head.boundaries {
                    let novel = word.text != head.text
                    // Even two pairs of initials supply a useful context for
                    // the second pair. Never reorder a bare four-letter alias.
                    let shortTail = n == 4 && start > 0 && edge.end == n && head.match == .short
                    if novel && head.match != .exact && history == 0 && !allowShortAlternates && !shortTail { continue }
                    let prior = log(Double(head.frequency) / Double(max(1, word.frequency)))
                    var bonus = 0.0
                    if start == 0, let rank = hints.firstIndex(where: { $0.text == word.text }) {
                        let source = hints[rank].source
                        bonus = (source == 3 ? (word.match == .short ? 15.0 : 8.5) : source == 2 ? 4.7 : source == 1 ? 2.1 : 1.0)
                            / (1 + Double(rank) * 0.09)
                    }
                    if novel && prior > (bonus > 0 ? 10 : 7.5) { continue }
                    let size = word.text.unicodeScalars.count
                    let prefix = size > 4 ? AssociationModel.history(String(word.text.unicodeScalars.prefix(4)))
                        : AssociationModel.history(word.text)
                    let suffix = size > 4 ? AssociationModel.history(word.text) : prefix
                    let strong = size > 1 && head.frequency >= 500
                    // A character's prior is centered on a common frequency
                    // in the training set. Remove the resulting length bias:
                    // splitting one syllable into two must pay for both. Use
                    // the same prior for a phrase and its component readings.
                    let length = min(size, 4)
                    let charPrior = model.prior(prefix, length: length)
                    let background = charPrior * 0.8 - Double(length) * 5.1
                    let lexical: Double
                    // Multiple abbreviated words supply less phonetic
                    // evidence. Give frequent readings a stronger prior.
                    if interleaved && word.match != .exact { lexical = 0.75 }
                    else if word.match == .short { lexical = 0.45 }
                    else if compound && bonus == 0 { lexical = 0.55 }
                    else { lexical = strong && bonus == 0 ? 0.75 : 0.32 }
                    var cost = delta * (interleaved ? 0.45 : 0.31) + prior * lexical - background - bonus
                    let lift = (word.match == .short ? 0.58 : 0.38) * max(-3, min(7, lexicalHints?[prefix] ?? 0))
                    // Subtract part of the phrase's context-free likelihood
                    // from its contextual score. This cancels the bias toward
                    // conversational words without suppressing cross-word
                    // evidence. Center on the head so the original path keeps
                    // its cost when compared with a different segmentation.
                    let strongTerm = compound && !single && size == 2 && !novel && word.frequency >= 1000
                    if (compound && options.count > 1) || strongTerm {
                        let cohesion = model.gain(history: 0, next: prefix, length: length)
                        if strongTerm {
                            // A frequent written term may be almost absent
                            // from chat. Compensate only the leading exact
                            // reading in a sequence of full words. The log
                            // scales are comparable for equal-length terms.
                            let gap = log(Double(word.frequency)) - charPrior - cohesion
                            cost -= min(6, max(0, gap - 5))
                        }
                        let intrinsic = background + cohesion
                        if let intrinsicHead {
                            cost += (single ? 0.8 : 0.5) * (intrinsic - intrinsicHead)
                        } else {
                            intrinsicHead = intrinsic
                        }
                    }
                    // The sentence boundary is only a weak signal after a
                    // committed prefix. Three Hanzi completely determine the
                    // four-gram ending, regardless of earlier hypotheses.
                    let ending: Double
                    if edge.end != n { ending = 0 }
                    else if !single { ending = 1 }
                    else if size > 1 { ending = 0.45 }
                    else { ending = history > 65535 ? 0.16 : 0 }
                    if ending > 0 && size >= 3 {
                        cost -= ending * model.gain(history: suffix, next: AssociationModel.ending, length: 1)
                    }
                    // Several close hypotheses often share the same last
                    // characters. The four-gram table cannot distinguish
                    // earlier text, so reuse a neighboring exact lookup.
                    var transitionCache: (key: UInt64, score: Double)?
                    var endingCache: (key: UInt64, score: Double)?
                    for (offset, step) in frontier.enumerated() {
                        // A stem can match many syllables. Explore its lower
                        // frequency alternatives only on the leading paths.
                        if offset >= active || step.cost > ceiling || (novel && word.match == .partial && offset >= 2) { break }
                        let nextHistory = (step.history << (16 * size)) | suffix
                        let context = step.history & 0xffff_ffff_ffff
                        var transition: Double
                        if let hit = transitionCache, hit.key == context {
                            transition = hit.score
                        } else {
                            transition = model.gain(history: step.history, next: prefix, length: length)
                            transitionCache = (context, transition)
                        }
                        // Only reuse a word-vector score for paths with the
                        // same immediate context as the one that produced it.
                        if lift != 0 && UInt32(truncatingIfNeeded: step.history) == UInt32(truncatingIfNeeded: beam[start][0].history) {
                            transition += lift
                        }
                        if offset < links.count, size > 1,
                           let pair = links[offset].first(where: { $0.text == word.text }) {
                            transition += pair.source == 3 ? 4.2 : 2.5
                        }
                        if ending > 0 && size < 3 {
                            let endingContext = nextHistory & 0xffff_ffff_ffff
                            if let hit = endingCache, hit.key == endingContext {
                                transition += hit.score
                            } else {
                                let gain = ending * model.gain(history: nextHistory, next: AssociationModel.ending, length: 1)
                                endingCache = (endingContext, gain)
                                transition += gain
                            }
                        }
                        // Charge once on entering a mixed path. An exact
                        // sentence should not lose to an accidental acronym.
                        let mixed = step.complete && word.match != .exact ? 4.0 : 0
                        let score = step.cost + cost - transition + mixed
                        if beam[edge.end].count == width, let last = beam[edge.end].last, last.cost <= score { continue }
                        let text = step.text + word.text
                        // Compare the final unified Hanzi before normalizing the whole
                        // string. Zero means unsupported or non-Hanzi, so compare as usual.
                        let tail = nextHistory & 0xffff
                        if let same = beam[edge.end].firstIndex(where: {
                            let other = $0.history & 0xffff
                            return (tail == other || tail == 0 || other == 0) && $0.text == text
                        }) {
                            if beam[edge.end][same].cost <= score { continue }
                            beam[edge.end].remove(at: same)
                        }
                        let next = Hypothesis(text: text, history: nextHistory,
                            cost: score, mask: step.mask | (word.boundaries << start),
                            complete: step.complete && word.match == .exact, lastStart: start)
                        let position = beam[edge.end].firstIndex { $0.cost > score } ?? beam[edge.end].endIndex
                        beam[edge.end].insert(next, at: position)
                        if beam[edge.end].count > width { beam[edge.end].removeLast() }
                    }
                }
                if let keyToSave, edge.end == route.end {
                    graph?.save(beam[edge.end], endingAt: edge.end, key: keyToSave)
                }
            }
        }
        if expandTail, !single, model.initials != nil, n >= 5, let winner = beam[n].first,
           !winner.complete, !keys.suffix(2).contains(where: { "aeiouv".utf8.contains($0) }) {
            let split = initialsStart(keys, mask: winner.mask)
            let expanded = expandFinalWord(beam[n], keys: keys, preceding: preceding, tailStart: split)
            return addAlternatePrefix(expanded, original: winner, prefixes: beam[split], split: split,
                                      keys: keys, preceding: preceding)
        }
        return beam[n]
    }

    /// When the last word is typed as initials, its left context is already
    /// available inside the sentence. Query the same contextual vocabulary as
    /// after a commit, without recursively converting or learning the prefix.
    private func expandFinalWord(_ paths: [Hypothesis], keys: [UInt8], preceding: String,
                                 tailStart: Int) -> [Hypothesis] {
        let winner = paths[0]
        let n = keys.count
        var split = tailStart
        // A short prefix cannot distinguish "wo xq bj" from a rare
        // four-character term. Keep the last word in that case. Across
        // word boundaries, a longer abbreviation needs positive support.
        if split < winner.lastStart {
            let depth = winner.mask.nonzeroBitCount - (n - split)
            // With less than the model's full four-character history,
            // require a wider lead before replacing an existing phrase.
            let floor: Double? = n - split < 3 ? nil : (depth < 4 ? 10 : 9)
            if n - split <= 4 && depth >= 2,
               let row = expand(paths, keys: keys, preceding: preceding, split: split,
                                stem: false, minimumScore: floor) {
                return row
            }
            split = winner.lastStart
        }
        let onset = keys[n-1] == 104 && [99, 115, 122].contains(keys[n-2])
        let stem = onset && split == n && winner.mask & (1 << (n - 2)) != 0
        if stem && winner.lastStart == n - 2 { split -= 2 }
        return expand(paths, keys: keys, preceding: preceding, split: split,
                      stem: stem, minimumScore: stem ? 12 : nil) ?? paths
    }

    private func expand(_ paths: [Hypothesis], keys: [UInt8], preceding: String, split: Int,
                        stem: Bool, minimumScore: Double?) -> [Hypothesis]? {
        let winner = paths[0]
        let n = keys.count
        guard split >= 2, (2...4).contains(n - split),
              winner.text.unicodeScalars.count == winner.mask.nonzeroBitCount else { return nil }
        let length = stem ? 1 : n - split
        let prefix = String(winner.text.unicodeScalars.dropLast(length))
        let context = preceding + prefix
        let history = AssociationModel.history(context)
        guard history != 0 else { return nil }
        let letters = Array(keys[split...])
        let current = String(winner.text.unicodeScalars.suffix(length))
        let key = AssociationModel.history(current)
        let margin = paths.dropFirst().first { !$0.text.hasSuffix(current) }.map { $0.cost - winner.cost } ?? 8
        // A full local history already informed the sentence beam. Avoid
        // counting that same evidence twice when ranking the final word.
        // Keep strong cross-boundary collocations, e.g. 一起 + 去吧.
        let crossing = model.gain(history: history, next: key, length: length)
            - model.gain(history: 0, next: key, length: length)
        let weight = n >= 7 && prefix.unicodeScalars.count >= 3 && crossing < 5 ? 0.5 : 1.0
        let prior = weight * min(3.5, 0.9 + 0.38 * max(0, margin))
        let repeated = prefix.hasSuffix(current)
        var ranked = lexicon.rankInitials(letters, words: [], after: context, history: history,
                                          model: model, minimumScore: minimumScore,
                                          sentencePrior: stem || repeated ? nil : (key, prior))
            .filter { !prefix.hasSuffix($0) }
        guard !ranked.isEmpty else { return nil }
        memory?.prioritize(&ranked, after: context)
        var expanded: [Hypothesis] = []
        let mask = winner.mask | (1 << (n - 1))
        for (index, word) in ranked.prefix(4).enumerated() {
            let text = prefix + word
            if text == winner.text { continue }
            expanded.append(Hypothesis(text: text, history: AssociationModel.history(text),
                                       cost: winner.cost + Double(index), mask: mask, complete: false, lastStart: split))
        }
        expanded.insert(winner, at: ranked.first == current ? 0 : 1)
        return expanded + paths.dropFirst().filter { path in !expanded.contains { $0.text == path.text } }
    }
}
