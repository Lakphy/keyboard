import KeyboardCore

/// A final, bounded merge of complete paths through the spelling graph.
/// The ordinary reading is the zero-cost reference. Edits and completions
/// use different raw log scores, so subtract each source's acceptance point
/// before comparing them. A smaller cost is better. Hard constraints (e.g.
/// don't commit untyped syllables with Space) are independent of the score.
struct WeightedReadings {
    private struct Path {
        var candidate: Candidate
        var cost: Double
        var floor: Int
        var mask: UInt64?
    }
    private var paths = [Path]()
    // A spelling can plausibly be either mixed initials or a one-key repair.
    // Keep the two competing interpretations together in the numeric row.
    private(set) var hasCompetingRepair = false
    let count: Int

    init(count: Int) { self.count = count }

    mutating func repair(_ hit: Lexicon.Correction, floor: Int, threshold: Double = 7.1,
                         prefix: String = "", suffix: String = "") {
        // The correction search already includes edit distance, keyboard
        // adjacency, frequency and the gain from the confirmed context.
        let cost = 0.56 * (threshold - hit.score) - 0.25
        add(Candidate(prefix + hit.text + suffix, consumed: count, reading: .correction), cost: cost, floor: floor)
    }

    mutating func completion(_ hit: Lexicon.Completion, longer: Bool, floor: Int) {
        // A credible refinement needs both a strong reading and contextual
        // support. Saturate the latter: it also contributes to hit.score.
        let evidence = 0.44 * (hit.score - 11) + 0.12 * min(3, hit.lift - 2.5)
        let cost = (longer ? 5.8 : -0.25) - evidence
        add(Candidate(hit.text, consumed: count, isSupplementary: longer),
            cost: cost, floor: longer ? max(5, floor) : floor,
            mask: !longer && floor == 0 ? hit.mask : nil)
    }

    private mutating func add(_ candidate: Candidate, cost: Double, floor: Int, mask: UInt64? = nil) {
        guard cost.isFinite else { return }
        let path = Path(candidate: candidate, cost: floor == 0 ? cost : max(Double(floor) - 0.5, cost),
                        floor: floor, mask: mask)
        if let i = paths.firstIndex(where: { $0.candidate.text == candidate.text }) {
            if paths[i].cost <= path.cost { return }
            paths.remove(at: i)
        }
        let index = paths.firstIndex { $0.cost > path.cost } ?? paths.endIndex
        paths.insert(path, at: index)
    }

    /// On the existing row use the beam margin for confidence when
    /// available. Unscored lexical and partial alternatives keep their
    /// relative order with a unit rank prior. Only the first page competes.
    mutating func resolve(_ row: inout [Candidate], beam: [SentenceDecoder.Hypothesis]) -> UInt64? {
        guard !paths.isEmpty else { return nil }
        paths.removeAll { path in
            guard let existing = row.first(where: { $0.text == path.candidate.text }) else { return false }
            return existing.consumed != count
        }
        guard let best = paths.first else { return nil }
        let gap = beam.count > 1 && beam[0].text == row.first?.text
            ? max(0, min(4, beam[1].cost - beam[0].cost)) : 1
        // Reject a marginal change to the default if competing sources
        // disagree or an unusually decisive sentence supports the original.
        let margin = min(0, paths.dropFirst().first?.cost ?? 0) - best.cost
        // A wide gap among *incomplete* spellings can just mean that the
        // intended reading wasn't reachable until this refinement.
        let confidence = beam.first?.complete == true ? max(0, gap - 1) : 0
        let canLead = margin >= 0.2 + 0.10 * confidence
        var next = 0
        var mask: UInt64?
        for (i, path) in paths.enumerated() {
            var at = max(next, path.floor, (i == 0 && canLead) ? 0 : 1)
            if at > 0 {
                let ceiling = path.floor <= 4 ? 4 : 8
                while at < min(row.count, ceiling), row[at].consumed == count,
                      Double(at) + 0.2 * (gap - 1) <= path.cost { at += 1 }
            }
            var item = path.candidate
            if let j = row.firstIndex(where: { $0.text == item.text }) {
                if j <= at {
                    if at == 0 { mask = path.mask }
                    next = max(next, j + 1)
                    continue
                }
                item = row.remove(at: j)
            }
            at = min(at, row.count)
            if at < 2, path.mask == nil, !item.isSupplementary, !row.isEmpty {
                hasCompetingRepair = true
            }
            row.insert(item, at: at)
            if at == 0 { mask = path.mask }
            next = at + 1
        }
        return mask
    }
}
