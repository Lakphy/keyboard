import Foundation

extension InitialsIndex {
    // The contrastive model was trained on whole words of length 2...4.
    // It cannot compare a whole word to a particle. Preserve the exact
    // positions of single characters as well as longer completions.
    func continuations(after context: String, row: [String], protected: String?,
                       signals: [UInt64: TopicIndex.Signal]? = nil, retrieved: [Neighbor]? = nil) -> [String] {
        // The global pool has little support for rare long dictionary terms.
        let slots = row.indices.prefix(9).filter { row[$0].utf8.count == 6 }
        guard !slots.isEmpty || (signals != nil && !row.isEmpty) else { return row }
        let terms = retrieved ?? neighbors(after: context)
        guard !terms.isEmpty else { return row }
        var ranked = slots.map { index in
            let weight = index == 0 && row[index] == protected ? 10 : Self.rankWeights[index]
            return (text: row[index], score: weight)
        }
        for (rank, term) in terms.prefix(6).enumerated() where term.lift >= 1.5 {
            guard let text = Self.text(term.key, length: 4 - (term.key.leadingZeroBitCount >> 4)),
                  !context.hasSuffix(text) else { continue }
            let strength = min(1.5, max(0.25, 1 + 0.25 * (term.value - 16)))
            let bonus = strength * Self.semanticWeights[rank]
            if let index = ranked.firstIndex(where: { $0.text == text }) {
                ranked[index].score += 0.27 + bonus
            } else if rank < 3 && term.lift >= 3.6 && !row.contains(text) {
                ranked.append((text, bonus))
            }
        }
        // A weak match should improve discovery without moving a stable
        // first choice. A corroborated alternative must clear a margin.
        if slots.first == 0, let leader = ranked.first {
            ranked[0].score = leader.score + 0.24
        }
        ranked.sort { $0.score > $1.score }
        var result = row
        for (i, position) in slots.enumerated() { result[position] = ranked[i].text }
        if let signals {
            // Rescue one whole word from outside the shortlist. Require a
            // strong semantic neighbor or agreement with the lexical model.
            // A frequent particle stays available at its original position.
            for term in terms.prefix(3) where term.lift >= 2 {
                let cue = signals[term.key]
                let supported = (cue?.adjacent ?? 0) + 0.5 * (cue?.related ?? 0) >= 0.002
                guard supported || (term.lift >= 3.8 && term.value >= 16),
                      let text = Self.text(term.key, length: 4 - (term.key.leadingZeroBitCount >> 4)),
                      !context.hasSuffix(text) else { continue }
                let position = 5
                if let i = result.firstIndex(of: text) {
                    if i <= position { break }
                    result.remove(at: i)
                }
                result.insert(text, at: min(result.count, position))
                if result.count > 9 { result.removeLast() }
                break
            }
        }
        return result
    }

    private static let rankWeights = (1...9).map { 1 / pow(Float($0), 0.75) }
    private static let semanticWeights = (1...6).map { 0.48 / pow(Float($0), 0.70) }
}
