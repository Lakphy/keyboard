import Foundation

extension InitialsIndex {
    // The contrastive model was trained on whole words of length 2...4.
    // It cannot compare a whole word to a particle. Preserve the exact
    // positions of single characters as well as longer completions.
    func continuations(after context: String, row: [String], protected: String?) -> [String] {
        // The global pool has little support for rare long dictionary terms.
        let slots = row.indices.prefix(9).filter { row[$0].utf8.count == 6 }
        guard !slots.isEmpty else { return row }
        let terms = neighbors(after: context)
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
        return result
    }

    private static let rankWeights = (1...9).map { 1 / pow(Float($0), 0.75) }
    private static let semanticWeights = (1...6).map { 0.48 / pow(Float($0), 0.70) }
}
