public enum InputKey: Equatable, Sendable {
    case character(Character), backspace, cancel, enter, space
    case cycleTone, previousTone, shortenSegment, undoSelection, endOfSpelling
    case structureShortcut, categorize(CandidateCategory), literal(String)
    case move(Int), page(Int), scrollTo(Int), toggleExpansion, select(Int), highlight(Int)
}

public enum InputResult: Equatable, Sendable {
    case pass, refresh, commit(String), clear
}

/// A session belongs to exactly one text client. No IMK or view code lives here.
public final class Composition {
    private let engine: any ConversionEngine
    private let suggestions: (any CandidateMixing)?
    public let isWordCompletion: Bool
    public var pageSize: Int { didSet { pageSize = min(9, max(1, pageSize)) } }
    public var usePunctuation = true
    public private(set) var raw = ""
    public private(set) var display = ""
    public private(set) var candidates: [Candidate] = []
    public private(set) var selection = 0
    public private(set) var expanded = false
    public private(set) var revision: UInt64 = 0
    private var layoutRows: [Range<Int>] = []
    private var columns: [Int] = []
    // Return resolves the spelling until the user explicitly navigates.
    // Moving back to the first item does not restore spelling mode.
    public private(set) var navigating = false
    public private(set) var markedCaret = 0
    // These two offsets count raw characters, not UTF-16 or inserted spaces.
    // Typing in the middle keeps the caret but releases a narrowed selection.
    private var editPoint: Int?
    private var segmentEnd: Int?
    public var visibleDigitCount: Int { max(0, min(currentRow.count, candidates.count - pageStart)) }
    public var rowIndex: Int { layoutRows.firstIndex { $0.contains(selection) } ?? selection / pageSize }
    private var currentRow: Range<Int> {
        if !layoutRows.isEmpty { return layoutRows[rowIndex] }
        let start = selection / pageSize * pageSize
        return start..<(start + pageSize)
    }
    public var pageStart: Int { currentRow.lowerBound }
    /// The renderer packs variable-width rows. Selection and number keys must
    /// use those exact ranges, including the last partially filled row.
    public func setRows(_ rows: [Range<Int>], columns: [Int] = []) {
        var start = 0
        for row in rows {
            guard row.lowerBound == start && (1...9).contains(row.count) else { return }
            start = row.upperBound
        }
        guard start == candidates.count, columns.isEmpty || columns.count == start else { return }
        layoutRows = rows
        self.columns = columns
    }
    private func invalidateRows() {
        revision &+= 1
        layoutRows.removeAll(keepingCapacity: true)
        columns.removeAll(keepingCapacity: true)
    }
    private func publish(_ primary: Conversion) {
        invalidateRows()
        // Keep unfiltered and every segment conversion in the primary language.
        // Tone filters and categories always start from the original reading.
        let conversion: Conversion
        if let suggestions, tone == 0, category == .frequency, editPoint == nil,
           segmentEnd == nil, selectedParts.isEmpty {
            conversion = suggestions.mixing(input: raw, primary: primary)
        } else {
            conversion = primary
        }
        display = prefix + conversion.markedText
        markedCaret = display.utf16.count
        if let editPoint {
            let spelling = conversion.markedText
            markedCaret = prefix.utf16.count + spelling.firstIndexAfterCode(editPoint).utf16Offset(in: spelling)
        }
        let length = raw.count
        // A normal conversion is already valid. Share its buffer with the
        // unfiltered snapshot. Keep the validation boundary for all engines.
        func valid(_ item: Candidate) -> Bool {
            !item.text.isEmpty && item.consumed > 0 && item.consumed <= length
        }
        let words = conversion.candidates
        candidates = words.allSatisfy(valid) ? words : words.filter(valid)
        selection = 0
    }

    /// Literal digits form phonetic boundaries. Keep the raw string intact so
    /// Backspace and Return can reproduce exactly what was typed.
    private func convertWithNumbers() -> Conversion {
        var remaining = raw[...]
        var output: [String] = []
        var resolved = ""
        var consumed = 0
        while !remaining.isEmpty {
            let code = remaining.prefix { !$0.isNumber }
            remaining.removeFirst(code.count)
            let digits = remaining.prefix { $0.isNumber }
            remaining.removeFirst(digits.count)
            let words = consumed > 0 ? engine.convert(String(code), context: .afterNumber) : engine.convert(String(code))
            if !code.isEmpty { output.append(words.markedText) }
            if !digits.isEmpty { output.append(String(digits)) }
            if remaining.isEmpty {
                let results = words.candidates.map { word in
                    let suffix = word.consumed == code.count ? digits : ""
                    return Candidate(resolved + word.text + suffix,
                                     consumed: consumed + word.consumed + suffix.count)
                }
                return Conversion(markedText: output.joined(separator: " "), candidates: results)
            }
            let best = words.candidates.first { $0.consumed == code.count }
            resolved += (best?.text ?? String(code)) + digits
            consumed += code.count + digits.count
        }
        return Conversion(markedText: raw, candidates: [])
    }

    public var isActive: Bool { !raw.isEmpty || !selectedParts.isEmpty }
    public private(set) var category = CandidateCategory.frequency
    public private(set) var tone = 0
    private var unfiltered: Conversion?
    public func annotation(for item: Candidate) -> String? {
        (engine as? any CandidateRefining)?.annotation(for: item, category: category)
    }

    private var selectedParts = [(code: String, text: String, verbatim: Bool)]()
    private var prefix: String { selectedParts.isEmpty ? "" : selectedParts.map(\.text).joined() }
    private var original: String { selectedParts.isEmpty ? raw : selectedParts.map(\.code).joined() + raw }
    private var nextDoubleQuoteOpens = true
    private var nextSingleQuoteOpens = true
    private var afterDigit = false

    public init(engine: any ConversionEngine, pageSize: Int = 7, suggestions: (any CandidateMixing)? = nil) {
        self.suggestions = suggestions
        self.engine = engine
        isWordCompletion = engine.isWordCompletion
        self.pageSize = min(9, max(1, pageSize))
    }

    @discardableResult public func reset() -> InputResult {
        raw = ""
        selectedParts.removeAll(keepingCapacity: true)
        display = ""
        markedCaret = 0
        navigating = false
        editPoint = nil
        segmentEnd = nil
        unfiltered = nil
        tone = 0
        category = .frequency
        invalidateRows()
        candidates = []
        selection = 0
        expanded = false
        return .clear
    }

    public func refresh(afterDeletion: Bool = false) -> InputResult {
        refresh(afterDeletion: afterDeletion, caret: nil)
    }

    private func refresh(afterDeletion: Bool = false, caret: Int?) -> InputResult {
        guard isActive else { return reset() }
        segmentEnd = nil
        editPoint = caret
        navigating = false
        let conversion: Conversion
        if raw.isEmpty { conversion = Conversion(markedText: "", candidates: []) }
        else if isWordCompletion { conversion = engine.convert(raw) }
        else if raw.contains(where: \.isNumber) { conversion = convertWithNumbers() }
        else if afterDeletion { conversion = engine.convert(raw, context: .afterDeletion) }
        else { conversion = engine.convert(raw) }
        unfiltered = conversion
        tone = 0
        category = .frequency
        publish(conversion)
        if candidates.isEmpty { expanded = false }
        return .refresh
    }

    public func supportsCategory(_ category: CandidateCategory) -> Bool {
        guard let original = unfiltered, let engine = engine as? any CandidateRefining else { return false }
        return !engine.refine(original, tone: tone, category: category).candidates.isEmpty
    }

    private func refine(tone: Int, category: CandidateCategory) -> Bool {
        guard let original = unfiltered, let engine = engine as? any CandidateRefining else { return false }
        let refined = engine.refine(original, tone: tone, category: category)
        // Keep the requested tone even when that tone has no candidates.
        // The next Tab continues from the visible mark instead of skipping it.
        if category == .frequency && refined.candidates.isEmpty && tone != 0
            && refined.markedText == original.markedText { return false }
        self.category = category
        self.tone = tone
        publish(refined)
        return true
    }

    private func shortenSegment() -> InputResult {
        guard let source = unfiltered, !expanded, !raw.contains(where: \.isNumber) else { return .refresh }
        let syllables = source.markedText.split(separator: " ")
        guard syllables.joined().count == raw.count else { return .refresh }
        var length = 0
        let end = editPoint ?? raw.count
        for syllable in syllables {
            if length + syllable.count >= end { break }
            length += syllable.count
        }
        return setSegment(end: length)
    }

    private func setSegment(end: Int) -> InputResult {
        guard end > 0, end < raw.count else {
            return refresh(caret: end == 0 ? 0 : nil)
        }
        let left = engine.convert(String(raw.prefix(end)), context: .afterDeletion)
        // Preserve already recognized syllable boundaries. A stand-alone
        // prefix or suffix need not be in the lexicon (e.g. half a phrase).
        var spelling = unfiltered?.markedText ?? raw
        let split = spelling.firstIndexAfterCode(end)
        if split < spelling.endIndex, spelling[split] != " " {
            let right = engine.convert(String(raw.dropFirst(end)))
            let suffix = right.candidates.isEmpty ? String(spelling[split...]) : right.markedText
            spelling = left.markedText + " " + suffix
        }
        let narrowed = Conversion(markedText: spelling, candidates: left.candidates)
        segmentEnd = end
        editPoint = end
        navigating = false
        tone = 0
        category = .frequency
        unfiltered = narrowed
        publish(narrowed)
        return .refresh
    }

    private func takePrefix(_ count: Int, as text: String, verbatim: Bool) -> InputResult {
        // An explicitly shortened spelling pins the insertion point to
        // the chosen prefix. A partial match from a full search (e.g. a
        // tone-filtered word) leaves the insertion point at the end.
        let pinBoundary = segmentEnd != nil
        let previous = unfiltered?.markedText
        selectedParts.append((String(raw.prefix(count)), text, verbatim))
        raw.removeFirst(count)
        expanded = false
        let result = refresh()
        if candidates.isEmpty, let previous {
            let start = previous.firstIndexAfterCode(count)
            let suffix = previous[start...].drop(while: { $0 == " " })
            if suffix.filter({ $0 != " " }) == raw { display = prefix + suffix }
        }
        markedCaret = pinBoundary ? prefix.utf16.count : display.utf16.count
        return result
    }

    private func confirmCandidate() -> InputResult {
        // Empty category pages still have a default candidate in the
        // frequency list. A genuinely unconvertible spelling stays literal.
        if candidates.isEmpty && category != .frequency {
            _ = refine(tone: tone, category: .frequency)
        }
        return candidates.isEmpty ? endComposition() : choose(selection)
    }

    private func pressReturn() -> InputResult {
        if navigating { return confirmCandidate() }
        if let end = segmentEnd {
            return takePrefix(end, as: String(raw.prefix(end)), verbatim: true)
        }
        if tone != 0, unfiltered?.markedText.contains(" ") == false {
            return finish(display)
        }
        return endComposition()
    }

    private func undoSelection() -> InputResult {
        guard let last = selectedParts.popLast() else { return .refresh }
        raw = last.code + raw
        return refresh()
    }

    private func finish(_ result: String) -> InputResult {
        reset()
        return .commit(result)
    }

    /// Focus loss always preserves spelling, even when Return would choose a word.
    public func endComposition() -> InputResult {
        isActive ? finish(prefix + raw) : .pass
    }

    private func choose(_ index: Int) -> InputResult {
        guard candidates.indices.contains(index) else { return .refresh }
        let candidate = candidates[index]
        if candidate.consumed < raw.count {
            return takePrefix(candidate.consumed, as: candidate.text, verbatim: false)
        }
        let final = prefix + candidate.text
        let input = original
        if !candidate.isSupplementary, !input.contains(where: \.isNumber), !selectedParts.contains(where: \.verbatim) {
            engine.recordSelection(input: input, text: final)
        }
        return finish(final)
    }

    public func handle(_ key: InputKey) -> InputResult {
        let wasDigit = afterDigit
        afterDigit = false
        if case .character(let c) = key {
            if engine.accepts(c, after: raw) {
                let input = original
                // Only the final part of a long composition needs to
                // distinguish letters from separators and literal digits.
                if input.utf8.count >= 64 {
                    let length = input.count
                    if length >= 127 || (length >= 64 && input.lazy.filter({ $0 != "'" && !$0.isNumber }).prefix(64).count == 64) {
                        return .refresh
                    }
                }
                if let offset = editPoint, offset < raw.count {
                    raw.insert(c, at: raw.index(raw.startIndex, offsetBy: offset))
                    return refresh(caret: offset + 1)
                }
                raw.append(c)
                return refresh()
            }
            if isActive {
                switch c {
                case "1"..."9":
                    guard let digit = c.wholeNumberValue else { return .pass }
                    return digit <= currentRow.count ? choose(pageStart + digit - 1) : .refresh
                case "=", "]": if !isWordCompletion { return handle(.page(1)) }
                case "-", "[": if !isWordCompletion { return handle(.page(-1)) }
                default: break
                }
            }
            afterDigit = c.isNumber
            if wasDigit && c == "." { return .pass }
            var symbol = usePunctuation ? engine.punctuation(c) : nil
            if symbol == "“" {
                if !nextDoubleQuoteOpens { symbol = "”" }
                nextDoubleQuoteOpens.toggle()
            } else if symbol == "‘" {
                if !nextSingleQuoteOpens { symbol = "’" }
                nextSingleQuoteOpens.toggle()
            }
            if isActive {
                let tail: String
                if candidates.indices.contains(selection) {
                    let selected = candidates[selection]
                    tail = selected.text + raw.dropFirst(selected.consumed)
                } else {
                    tail = raw
                }
                return finish(prefix + tail + (symbol ?? String(c)))
            }
            return symbol.map(InputResult.commit) ?? .pass
        }
        guard isActive else { return .pass }
        switch key {
        case .literal(let text):
            guard text.count == 1, let c = text.first, c.isASCII && c.isNumber,
                  original.count < 127, original.filter(\.isNumber).count < 32 else { return .refresh }
            raw.append(c)
            return refresh()
        case .shortenSegment: return shortenSegment()
        case .structureShortcut:
            if refine(tone: tone, category: .structure) { expanded = true }
        case .undoSelection: return undoSelection()
        case .endOfSpelling:
            if editPoint != nil { return refresh() }
            markedCaret = display.utf16.count
        case .cycleTone, .previousTone:
            let step = key == .previousTone ? -1 : 1
            for offset in 1...5 {
                if refine(tone: (tone + step * offset + 5) % 5, category: .frequency) { break }
            }
        case .categorize(let order):
            if refine(tone: tone, category: order) {
                expanded = true
                navigating = true
            }
        case .cancel: return reset()
        case .enter: return pressReturn()
        case .backspace:
            if raw.isEmpty { return undoSelection() }
            if let offset = editPoint {
                guard offset > 0 else { return .refresh }
                raw.remove(at: raw.index(raw.startIndex, offsetBy: offset - 1))
                return refresh(afterDeletion: true, caret: offset - 1)
            }
            raw.removeLast()
            return refresh(afterDeletion: true)
        case .space: return confirmCandidate()
        case .move(let delta):
            if let editPoint, !expanded, !navigating, delta == 1 {
                return setSegment(end: min(raw.count, editPoint + 1))
            }
            navigating = true
            selection = max(0, min(candidates.count - 1, selection + delta))
        case .page(let direction):
            navigating = true
            if layoutRows.isEmpty {
                let start = pageStart + direction * pageSize
                if candidates.indices.contains(start) { selection = start }
            } else {
                let dest = rowIndex + direction
                if layoutRows.indices.contains(dest) {
                    let row = layoutRows[dest]
                    // Keep the visual column, even across a multi-slot phrase.
                    if columns.indices.contains(selection) {
                        let column = columns[selection]
                        selection = row.last(where: { columns[$0] <= column }) ?? row.lowerBound
                    } else {
                        selection = min(row.upperBound - 1, row.lowerBound + selection - pageStart)
                    }
                }
            }
        case .toggleExpansion:
            navigating = true
            if !expanded && tone != 0 && candidates.count <= pageSize { return .refresh }
            if expanded && selection >= pageSize { selection = 0 }
            expanded.toggle()
            invalidateRows()
            if !expanded && category != .frequency {
                _ = refine(tone: tone, category: .frequency)
            }
        case .select(let index): return choose(index)
        case .highlight(let index), .scrollTo(let index):
            if candidates.indices.contains(index) {
                selection = index
                navigating = true
            }
        case .character: break
        }
        return .refresh
    }
}

private extension String {
    /// Only spaces inserted by the segmenter are absent from the raw spelling.
    func firstIndexAfterCode(_ count: Int) -> Index {
        var consumed = 0
        var index = startIndex
        while index != endIndex && consumed < count {
            if self[index] != " " { consumed += 1 }
            formIndex(after: &index)
        }
        return index
    }
}
