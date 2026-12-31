/// A two-position ranking penalty within eligible Chinese slots. Keeping
/// the visible prefix separate preserves its total width and every word.
public enum CandidatePriority {
    public static func lower<Item>(_ items: inout [Item], in range: Range<Int>,
                                   demoted: (String) -> Bool, text: (Item) -> String?) {
        guard range.count > 1, range.lowerBound >= 0, range.upperBound <= items.count else { return }
        var slots = [(index: Int, rank: Int, penalty: Int)]()
        for i in range {
            guard let word = text(items[i]), !word.isEmpty,
                  word.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }) else { continue }
            let penalty = demoted(word) ? 2 : 0
            slots.append((i, slots.count + penalty, penalty))
        }
        guard slots.contains(where: { $0.penalty > 0 }) else { return }
        let ordered = slots.sorted { ($0.rank, $0.penalty) < ($1.rank, $1.penalty) }.map { items[$0.index] }
        for (slot, item) in zip(slots, ordered) { items[slot.index] = item }
    }
}
