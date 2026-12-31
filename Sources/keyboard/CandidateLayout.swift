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
        var completionStart: Int?

        var unsupportedEmoji: String? {
            guard let first = text.unicodeScalars.first, first.value >= 0x1F000,
                  !first.properties.isEmoji, let name = PinyinEngine.emojiName(text) else { return nil }
            // Short labels for the two new directional thumbs and their
            // ordered light-to-dark modifiers. The tooltip has the full name.
            if first.value == 0x1FAF9 || first.value == 0x1FAFA {
                let base = first.value == 0x1FAF9 ? "左指" : "右指"
                if let tone = text.unicodeScalars.last?.value, (0x1F3FB...0x1F3FF).contains(tone) {
                    return base + String(tone - 0x1F3FA)
                }
                return base
            }
            return name
        }
    }
    struct Row: Identifiable {
        let id: Int
        let cells: [Cell]
        let group: String?
    }
    /// The Emoji browser can contain thousands of sequences. Its cell IDs
    /// are offsets in the same immutable candidate snapshot as the hit map.
    /// Materialize only the viewport and its two animation buffer rows.
    enum Rows: RandomAccessCollection {
        case packed([Row])
        case emoji([Candidate], columns: Int, cellWidth: CGFloat)

        var startIndex: Int { 0 }
        var endIndex: Int {
            switch self {
            case .packed(let rows): rows.count
            case .emoji(let words, let columns, _): (words.count + columns - 1) / columns
            }
        }

        subscript(index: Int) -> Row {
            switch self {
            case .packed(let rows): return rows[index]
            case .emoji(let words, let columns, let width):
                let start = index * columns
                let cells = (start..<Swift.min(start + columns, words.count)).map { id in
                    let n = id - start
                    let span = floor(CGFloat(n + 1) * width) - floor(CGFloat(n) * width)
                    return Cell(id: id, text: words[id].text, width: span, number: n + 1)
                }
                return Row(id: index, cells: cells, group: nil)
            }
        }

        func window(_ range: Range<Int>) -> ArraySlice<Row> {
            switch self {
            case .packed(let rows): return rows[range]
            case .emoji: return range.map { self[$0] }[...]
            }
        }

        func indexOfRow(startingAt id: Int) -> Int? {
            switch self {
            case .packed(let rows): return rows.firstIndex { $0.cells.first?.id == id }
            case .emoji(let words, let columns, _):
                return words.indices.contains(id) && id % columns == 0 ? id / columns : nil
            }
        }

        // A wheel gesture moves the document immediately, retaining the
        // highlighted screen slot even when skipping hundreds of rows.
        func emojiScroll(first: Int, selection: Int, by delta: Int) -> (first: Int, selection: Int)? {
            guard case .emoji(let words, let columns, _) = self, words.indices.contains(selection) else { return nil }
            let next = Swift.max(0, Swift.min(count - 5, first + delta))
            guard next != first else { return nil }
            let index = selection + (next - first) * columns
            return (next, Swift.max(0, Swift.min(words.count - 1, index)))
        }
    }
    let rows: Rows
    let size: CGSize
    let expanded: Bool
    // A compact English row can expand into fewer than five rows. Predict
    // the direction of its button with the same packing rules as the grid.
    let expansionHeight: CGFloat
    let isWordCompletion: Bool
    let isPrediction: Bool
    var showsCategories: Bool { !isWordCompletion && !isPrediction }
    var showsExpandButton: Bool { !expanded && (more || showsCategories) }
    let more: Bool
    let grouped: Bool
    let category: CandidateCategory
    let revision: UInt64
    var showsReadings: Bool { category == .structure }
    static let height: CGFloat = 28
    static let width: CGFloat = 397
    static let predictionHintWidth: CGFloat = 58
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

    /// Top-left coordinates in the visible panel. Only the frequency list
    /// and prediction strip offer word actions, never the grid's buffer rows.
    func menuCell(at point: CGPoint, first: Int) -> Cell? {
        guard category == .frequency, !isWordCompletion, rows.indices.contains(first) else { return nil }
        let y = point.y - rowInset
        var x = point.x - rowInset - (isPrediction ? Self.predictionHintWidth : 0)
        guard y >= 0, y < (expanded ? Self.gridHeight : Self.height),
              x >= 0, point.x < size.width - rowTrailing - (showsExpandButton ? 28 : 0) else { return nil }
        let row = first + Int(y / Self.height)
        guard rows.indices.contains(row) else { return nil }
        for cell in rows[row].cells {
            x -= cell.width
            if x < 0 { return cell }
        }
        return nil
    }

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

    private static func split(_ option: Candidate) -> Int? {
        guard option.isSupplementary, option.consumed > 0,
              option.text.utf8.count > 3 * option.consumed,
              option.text.unicodeScalars.allSatisfy({ $0.properties.isIdeographic })
        else { return nil }
        return option.consumed
    }

    // Demotion and display must agree about which cells fit on the strip.
    static func compactRow(_ options: [Candidate], available: CGFloat, limit: Int) -> (cells: [Cell], width: CGFloat) {
        let capacity = max(1, min(available, width) - 27)
        var taken: CGFloat = 0
        var items: [Cell] = []
        items.reserveCapacity(min(options.count, 9, limit))
        for (index, option) in options.prefix(min(9, limit)).enumerated() {
            let size = min(capacity, naturalWidth(option.text))
            guard taken + size <= capacity else { break }
            items.append(Cell(id: index, text: option.text, width: size, number: index + 1,
                              completionStart: split(option)))
            taken += size
        }
        return (items, taken)
    }

    // The prediction row never has an overflow page. Its visible cells are
    // the entire set that can be selected with Tab followed by a number.
    init(predictions: [String], available: CGFloat, limit: Int) {
        expanded = false
        expansionHeight = Self.height
        isWordCompletion = false
        isPrediction = true
        category = .frequency
        grouped = false
        more = false
        revision = 0
        var width = Self.predictionHintWidth
        var items: [Cell] = []
        for (index, word) in predictions.prefix(min(9, limit)).enumerated() {
            let size = Self.naturalWidth(word)
            guard width + size <= min(available, Self.width) else { break }
            items.append(Cell(id: index, text: word, width: size, number: index + 1))
            width += size
        }
        rows = .packed([Row(id: 0, cells: items, group: nil)])
        size = CGSize(width: width, height: Self.height)
    }

    init(session: Composition, available: CGFloat, limit: Int, catalog: CharacterCatalog?) {
        let options = session.candidates
        let width = min(max(1, available), Self.width)
        expanded = session.expanded
        isWordCompletion = session.isWordCompletion
        isPrediction = false
        category = session.category
        grouped = expanded && [.strokes, .radical].contains(category)
        revision = session.revision
        let slotCount = 6
        let reading = category == .structure
        let reserved: CGFloat = grouped ? 28 : 0
        let usable = max(1, width - Self.gridInset - Self.scrollWidth - reserved)
        let slotWidth = max(1, reading ? floor(usable / 2) / 3 : floor(usable / CGFloat(slotCount)))
        func slots(_ measured: CGFloat) -> Int {
            reading ? 3 : min(slotCount, max(1, Int(ceil(measured / slotWidth))))
        }
        func wordHeight(_ count: Int) -> CGFloat {
            CGFloat(min(5, max(1, count))) * Self.height + 2 * Self.gridInset
        }
        if !expanded {
            let (items, taken) = Self.compactRow(options, available: width, limit: limit)
            more = items.count < options.count
            rows = .packed([Row(id: 0, cells: items, group: nil)])
            session.pageSize = max(1, items.count)
            // Even a short spelling has an Emoji browser and other tabs.
            let compact = taken + (isWordCompletion ? 0 : 28)
            size = CGSize(width: more ? width : min(width, compact), height: Self.height)
            if isWordCompletion && more {
                var count = 1, occupied = 0, words = 0
                for (index, option) in options.enumerated() {
                    let span = slots(index < items.count ? items[index].width : Self.naturalWidth(option.text))
                    if occupied + span > slotCount || words >= limit {
                        count += 1
                        if count == 5 { break }
                        occupied = 0
                        words = 0
                    }
                    occupied += span
                    words += 1
                }
                expansionHeight = wordHeight(count)
            } else {
                expansionHeight = Self.expandedHeight
            }
            return
        }
        if category == .emoji {
            let columns = max(1, min(9, limit, Int(usable / 40)))
            session.pageSize = columns
            rows = .emoji(options, columns: columns, cellWidth: usable / CGFloat(columns))
            more = rows.count > 5
            expansionHeight = Self.expandedHeight
            size = CGSize(width: width, height: expansionHeight)
            return
        }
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
            let span = slots(measured)
            let offset = CGFloat(used) * slotWidth
            if used + span > slotCount || cells.count >= limit || previousGroup != group ||
                (grouped && offset + measured > usable) { flush() }
            if previousGroup != group { rowLabel = group }
            previousGroup = group
            columns.append(used)
            let availableWidth = max(1, usable - CGFloat(used) * slotWidth)
            let cell = Cell(id: index, text: option.text, width: min(availableWidth, CGFloat(span) * slotWidth),
                            number: cells.count + 1, detail: reading ? catalog?.readings(of: option.text) : nil,
                            completionStart: Self.split(option))
            cells.append(cell)
            used += span
        }
        flush()
        session.setRows(ranges, columns: columns)
        rows = .packed(result)
        more = result.count > 5
        // Switching tabs should never move the footer under the pointer.
        expansionHeight = isWordCompletion ? wordHeight(result.count) : Self.expandedHeight
        size = CGSize(width: width, height: expansionHeight)
    }
}

struct CandidatePosition {
    static let gap: CGFloat = 6

    // Prefer the space below for the surface being presented, even when
    // expanding later will require using the other side of the line.
    static func above(height: CGFloat, caret: NSRect, visible: NSRect) -> Bool {
        let below = caret.minY - gap - visible.minY
        let above = visible.maxY - caret.maxY - gap
        return below < height && above > below
    }

    static func frame(size: CGSize, caret: NSRect, visible: NSRect) -> NSRect {
        let width = min(size.width, visible.width)
        let height = min(size.height, visible.height)
        let x = min(max(visible.minX, caret.minX - 16), visible.maxX - width)
        let opensUp = above(height: height, caret: caret, visible: visible)
        let y = opensUp ? (caret.maxY + gap).rounded(.up) : (caret.minY - gap - height).rounded(.down)
        let clamped = min(max(visible.minY, y), visible.maxY - height)
        return NSRect(x: max(visible.minX, x.rounded(.down)), y: clamped, width: width, height: height)
    }
}
