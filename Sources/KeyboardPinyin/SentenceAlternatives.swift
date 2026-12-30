extension SentenceDecoder {
    /// Count runs, not letters. A single group of trailing initials,
    /// however long, is handled separately by the contextual word model.
    func hasMixedRuns(_ keys: [UInt8], _ mask: UInt64) -> Bool {
        let singles = mask & ((mask >> 1) | (1 << (keys.count - 1)))
        var starts = singles & ~(singles << 1)
        var count = 0
        while starts != 0 && starts.trailingZeroBitCount < keys.count {
            if !"aeiouv".utf8.contains(keys[starts.trailingZeroBitCount]) { count += 1 }
            if count == 2 { return true }
            starts &= starts - 1
        }
        return false
    }

    /// A trailing word may span several steps of the winning path. Look
    /// one key past the four-letter limit to detect an overlong run.
    func initialsStart(_ keys: [UInt8], mask: UInt64) -> Int {
        var split = keys.count
        while split > 0 && keys.count - split <= 4 && mask & (1 << (split - 1)) != 0
                && !"aeiouv".utf8.contains(keys[split - 1]) {
            split -= 1
        }
        return split
    }

    /// Reuse one close, fully spelled prefix that lost during suffix
    /// scoring. Its own context may support a different whole word. Do
    /// not displace the winning path or recompute any prefix.
    func addAlternatePrefix(_ expanded: [Hypothesis], original: Hypothesis,
                            prefixes: [Hypothesis], split: Int,
                            keys: [UInt8], preceding: String) -> [Hypothesis] {
        let length = keys.count - split
        guard (2...4).contains(length), split >= 4, keys.count <= 24,
              let index = model.initials, let best = prefixes.first else { return expanded }
        let mask = original.mask & ((1 << split) - 1)
        guard mask.nonzeroBitCount >= 2, let alternative = prefixes.prefix(3).first(where: {
            $0.complete && $0.cost <= best.cost + 2 && $0.mask == mask && !original.text.hasPrefix($0.text)
        }) else { return expanded }

        // The lower path needs just one candidate from verified readings.
        // No topic search, compound lookup or supplementary conversions.
        let context = preceding + alternative.text
        let terms = index.matches(Array(keys[split...]), after: context)
        var top: (key: UInt64, score: Float)?
        for term in terms {
            let prior = term.prior == 0 ? 0.76 * term.frequency - 1.5
                : 0.4 * term.frequency + 0.65 * term.prior
            let score = prior + 0.85 * term.lift
            if score > (top?.score ?? -.infinity) { top = (term.word, score) }
        }
        guard let top, let first = InitialsIndex.text(top.key, length: length),
              !alternative.text.hasSuffix(first) else { return expanded }
        let text = alternative.text + first
        guard !expanded.prefix(4).contains(where: { $0.text == text }) else { return expanded }
        let candidate = Hypothesis(text: text, history: AssociationModel.history(text), cost: original.cost + 4,
                                   mask: original.mask, complete: false, lastStart: split)
        var result = expanded.filter { $0.text != text }
        result.insert(candidate, at: min(result.count, 3))
        return result
    }
}
