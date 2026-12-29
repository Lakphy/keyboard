import AppKit
import KeyboardCore
import KeyboardPinyin

/// Measurement and hit testing share a single layout. The short strip has a
/// stable footprint, while the grid wraps long words onto integral slots.
struct CandidateLayout {
    struct Cell: Identifiable {
        let id: Int
        let text: String
        let width: CGFloat
        let number: Int
        var detail: String?
    }
    struct Row: Identifiable {
        let id: Int
        let cells: [Cell]
        let group: String?
    }
    let rows: [Row]
    let size: CGSize
    let expanded: Bool
    let isWordCompletion: Bool
    var showsCategories: Bool { !isWordCompletion }
    let more: Bool
    let grouped: Bool
    let category: CandidateCategory
    let revision: UInt64
    var showsReadings: Bool { category == .structure }
    static let height: CGFloat = 28
    static let width: CGFloat = 397
    // The colored aperture is already inset from its hit target. Align its
    // visible edge with the scrollbar and category track, not the row bounds.
    static let focusInset: CGFloat = 2
    static let margin: CGFloat = 6
    static let gridInset = margin - focusInset
    static let thumbWidth: CGFloat = 4
    static let scrollWidth = 2 * margin + thumbWidth
    static let trackHeight: CGFloat = 30
    static let lensInset: CGFloat = 2.5
    static let lensHeight = trackHeight - 2 * lensInset
    static func tabWidth(in width: CGFloat) -> CGFloat {
        max(1, (width - 2 * (margin + lensInset)) / CGFloat(CandidateCategory.allCases.count))
    }
    static let trackGap: CGFloat = 2
    static let gridHeight = 5 * height
    static let footerHeight = trackGap + trackHeight + margin
    static let expandedHeight = gridInset + gridHeight + footerHeight

    var rowInset: CGFloat { expanded ? Self.gridInset : 0 }
    var rowTrailing: CGFloat { expanded && more ? Self.scrollWidth : rowInset }

    // The system CJK font uses a constant advance for unified ideographs.
    // Measure that advance once. Mixed scripts, selectors and emoji still
    // go through the text shaper, including any user-defined phrase.
    private static let ideographAdvance = ("一" as NSString)
        .size(withAttributes: [.font: NSFont.systemFont(ofSize: 16)]).width

    static func naturalWidth(_ text: String) -> CGFloat {
        var count = 0
        for scalar in text.unicodeScalars {
            guard (0x4e00...0x9fff).contains(scalar.value) else {
                let length = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 16)]).width
                let padding: CGFloat = text.first.map(CharacterCatalog.isEmoji) == true ? 22 : 24
                return max(41, ceil(length) + padding)
            }
            count += 1
        }
        return max(41, ceil(CGFloat(count) * ideographAdvance) + 24)
    }

    init(session: Composition, available: CGFloat, limit: Int, catalog: CharacterCatalog?) {
        let options = session.candidates
        let width = min(max(1, available), Self.width)
        expanded = session.expanded
        isWordCompletion = session.isWordCompletion
        category = session.category
        grouped = expanded && [.strokes, .radical].contains(category)
        revision = session.revision
        if !expanded {
            let capacity = max(1, width - 27)
            let visibleLimit = min(9, limit)
            var taken: CGFloat = 0
            var items: [Cell] = []
            items.reserveCapacity(min(options.count, visibleLimit))
            for (index, option) in options.prefix(visibleLimit).enumerated() {
                let size = min(capacity, Self.naturalWidth(option.text))
                guard taken + size <= capacity else { break }
                items.append(Cell(id: index, text: option.text, width: size, number: index + 1))
                taken += size
            }
            more = items.count < options.count
            rows = [Row(id: 0, cells: items, group: nil)]
            session.pageSize = max(1, items.count)
            size = CGSize(width: more ? width : min(width, taken), height: Self.height)
            return
        }
        let slotCount = 6
        let reading = category == .structure
        let reserved: CGFloat = grouped ? 28 : 0
        let usable = max(1, width - Self.gridInset - Self.scrollWidth - reserved)
        let slotWidth = max(1, reading ? floor(usable / 2) / 3 : floor(usable / CGFloat(slotCount)))
        var columns: [Int] = []
        var result: [Row] = []
        var ranges: [Range<Int>] = []
        var cells: [Cell] = []
        columns.reserveCapacity(options.count)
        result.reserveCapacity(options.count / slotCount + 1)
        ranges.reserveCapacity(options.count / slotCount + 1)
        var used = 0
        var previousGroup: String?
        var rowLabel: String?
        func flush() {
            guard let first = cells.first else { return }
            ranges.append(first.id ..< first.id + cells.count)
            result.append(Row(id: result.count, cells: cells, group: rowLabel))
            cells = []
            rowLabel = nil
            used = 0
        }
        for (index, option) in options.enumerated() {
            let group = grouped ? catalog?.displayGroupLabel(for: option.text, category: category) : nil
            let measured = reading ? 0 : Self.naturalWidth(option.text)
            let span = reading ? 3 : min(slotCount, max(1, Int(ceil(measured / slotWidth))))
            let offset = CGFloat(used) * slotWidth
            if used + span > slotCount || cells.count >= limit || previousGroup != group ||
                (grouped && offset + measured > usable) { flush() }
            if previousGroup != group { rowLabel = group }
            previousGroup = group
            columns.append(used)
            let availableWidth = max(1, usable - CGFloat(used) * slotWidth)
            let cell = Cell(id: index, text: option.text, width: min(availableWidth, CGFloat(span) * slotWidth),
                            number: cells.count + 1, detail: reading ? catalog?.readings(of: option.text) : nil)
            cells.append(cell)
            used += span
        }
        flush()
        session.setRows(ranges, columns: columns)
        rows = result
        more = result.count > 5
        // Switching tabs should never move the footer under the pointer.
        let wordHeight = CGFloat(min(5, max(1, result.count))) * Self.height + 2 * Self.gridInset
        size = CGSize(width: width, height: isWordCompletion ? wordHeight : Self.expandedHeight)
    }
}

struct CandidatePosition {
    static func frame(size: CGSize, caret: NSRect, visible: NSRect) -> NSRect {
        let width = min(size.width, visible.width)
        let height = min(size.height, visible.height)
        let x = min(max(visible.minX, caret.minX - 16), visible.maxX - width)
        // Resolve both states against the full grid, even for a short strip.
        // Otherwise a strip that fits below can jump across the caret on ↓.
        let gap: CGFloat = 6
        let below = caret.minY - gap - visible.minY
        let above = visible.maxY - caret.maxY - gap
        let opensUp = below < CandidateLayout.expandedHeight && above > below
        let y = opensUp ? caret.maxY + gap : caret.minY - gap - height
        let clamped = min(max(visible.minY, y), visible.maxY - height)
        return NSRect(x: x.rounded(.down), y: clamped.rounded(.down), width: width, height: height)
    }
}
