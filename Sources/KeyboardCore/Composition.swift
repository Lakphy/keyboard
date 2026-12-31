public enum InputKey: Equatable, Sendable {
    case character(Character), backspace, cancel, enter, space
    case keypadDecimal
    case cycleTone, previousTone, shortenSegment, undoSelection, startOfSpelling, endOfSpelling
    case deleteForward, deleteSyllable, endKey
    case structureShortcut, categorize(CandidateCategory), literal(String)
    case move(Int), page(Int), scrollTo(Int), toggleExpansion, select(Int), highlight(Int)
}

public enum InputResult: Equatable, Sendable {
    case pass, refresh, commit(String), clear
}

/// A session belongs to exactly one text client. No IMK or view code lives here.
public final class Composition {
    private let engine: any ConversionEngine
    private let incremental: (any IncrementalConverter)?
    private let suggestions: (any CandidateMixing)?
    public let isWordCompletion: Bool
    public var pageSize: Int { didSet { pageSize = min(9, max(1, pageSize)) } }
    public var usePunctuation = true
    /// A client can suspend learning locally without mutating the shared engine.
    public var allowsSelectionLearning = true
    /// A native host can defer learning until it has verified insertion.
    public var onSelection: ((String, String) -> Void)?
    /// Lifetime is managed by the text session, across composition resets.
    public var context = "" {
        didSet {
            guard context != oldValue else { return }
            if !context.isEmpty, let local = incremental as? any ContextualIncrementalConverter {
                local.resetSpelling()
            } else { incremental?.reset() }
        }
    }

    public func predictions(after context: String, limit: Int) -> [String] {
        guard limit > 0, !context.isEmpty,
              let predictor = engine as? any ContextualConversionEngine else { return [] }
        if let local = incremental as? any ContextualIncrementalConverter {
            return local.predictions(after: context, limit: limit)
        }
        return predictor.predictions(after: context, limit: limit)
    }

    private func contextualConversion(_ code: String, afterDeletion: Bool = false) -> Conversion {
        if let incremental {
            return incremental.convert(code, preceding: context + prefix, afterDeletion: afterDeletion)
        }
        if (!context.isEmpty || !selectedParts.isEmpty),
           let predictor = engine as? any ContextualConversionEngine {
            return predictor.convert(code, preceding: context + prefix, afterDeletion: afterDeletion)
        }
        return afterDeletion ? engine.convert(code, context: .afterDeletion) : engine.convert(code)
    }
    public private(set) var raw = ""
    public private(set) var display = ""
    public private(set) var candidates: [Candidate] = []
    // Keep the decoded, mixed row only when a manual adjustment changed it.
    // Restoring priority must also restore a word supplied by a late ranker.
    private var beforeDemotion: [Candidate]?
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
        beforeDemotion = nil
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
        if let pendingPeriod { display += " " + pendingPeriod }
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

    /// Digits and periods inserted between syllables form phonetic boundaries.
    /// Keep the raw string intact for Backspace and Return.
    private func convertWithSeparators(_ raw: String) -> Conversion {
        var remaining = raw[...]
        var output: [String] = []
        var resolved = ""
        var consumed = 0
        var afterNumber = selectedParts.last?.code.last?.isNumber == true
        while !remaining.isEmpty {
            let code = remaining.prefix { !$0.isSpellingSeparator }
            remaining.removeFirst(code.count)
            let separators = remaining.prefix { $0.isSpellingSeparator }
            remaining.removeFirst(separators.count)
            let words = afterNumber
                ? engine.convert(String(code), context: .afterNumber) : engine.convert(String(code))
            if !code.isEmpty { output.append(words.markedText) }
            if !separators.isEmpty { output.append(String(separators)) }
            if remaining.isEmpty {
                let results = words.candidates.map { word in
                    let suffix = word.consumed == code.count ? separators : ""
                    return Candidate(resolved + word.text + suffix,
                                     consumed: consumed + word.consumed + suffix.count)
                }
                return Conversion(markedText: output.joined(separator: " "), candidates: results)
            }
            let best = words.candidates.first { $0.consumed == code.count }
            resolved += (best?.text ?? String(code)) + separators
            afterNumber = separators.last?.isNumber == true
            consumed += code.count + separators.count
        }
        return Conversion(markedText: raw, candidates: [])
    }

    public var isActive: Bool { !raw.isEmpty || !selectedParts.isEmpty }
    public private(set) var category = CandidateCategory.frequency
    public private(set) var tone = 0
    private var unfiltered: Conversion?
    public var primaryMatch: Conversion.Match? { unfiltered?.match }

    public var allowsCandidateEdits: Bool {
        isActive && !isWordCompletion && !isLiteral && tone == 0 && category == .frequency &&
        editPoint == nil && segmentEnd == nil && selectedParts.isEmpty && pendingPeriod == nil &&
        primaryMatch != .stroke && primaryMatch != .literalPrefix && !raw.contains(where: \.isSpellingSeparator)
    }

    /// Reorder the exact row used by Space, clicks and digits. Always start
    /// from its original order so navigation cannot compound the penalty.
    public func applyDemotions(_ demoted: ((String) -> Bool)?, visibleCount: ([Candidate]) -> Int) {
        guard allowsCandidateEdits, demoted != nil || beforeDemotion != nil else { return }
        let original = beforeDemotion ?? candidates
        var row = original
        if let demoted {
            let end = min(row.count, max(0, visibleCount(original)))
            let length = raw.utf8.count
            for range in [0..<end, end..<row.count] {
                // One-letter contextual completions may move among each
                // other, but never replace a normal phonetic candidate.
                for supplementary in [false, true] {
                    CandidatePriority.lower(&row, in: range, demoted: demoted) { item in
                        item.consumed == length && item.isSupplementary == supplementary ? item.text : nil
                    }
                }
            }
        }
        beforeDemotion = row == original ? nil : original
        if candidates != row {
            candidates = row
            invalidateRows()
        }
    }

    /// A cached contextual vote can only act on the initial spelling row.
    /// Never change the user's selection, a partial segment, or a second
    /// dictionary's lead (including an exact English word).
    public var allowsContextualRanking: Bool {
        guard let primary = unfiltered, !primary.protectsFirst, !isWordCompletion, beforeDemotion == nil,
              !navigating, !expanded, selection == 0, tone == 0, category == .frequency,
              editPoint == nil, segmentEnd == nil, selectedParts.isEmpty, pendingPeriod == nil, !isLiteral,
              let head = candidates.first, !head.isSupplementary, head.consumed == raw.utf8.count,
              head == primary.candidates.first, raw.utf8.allSatisfy({ (97...122).contains($0) }) else { return false }
        return true
    }

    /// Promote one verified reading synchronously, before presenting the row.
    /// New entries must carry spelling evidence supplied by the decoder.
    /// Keep the old default and its symbols together. Do not run a second
    /// language mix, which could change a visible English slot independently.
    @discardableResult
    public func promoteCandidate(_ candidate: Candidate, revision: UInt64) -> Bool {
        guard self.revision == revision, allowsContextualRanking, let primary = unfiltered,
              !candidate.isSupplementary, candidate.consumed == raw.utf8.count,
              primary.match != .preferred || candidate.isExactReading,
              !candidate.text.isEmpty, candidate.text != candidates.first?.text,
              candidate.text.unicodeScalars.allSatisfy({ (0x4e00...0x9fff).contains($0.value) }) else { return false }
        var promoted = candidate
        var words = primary.candidates
        let mixed = words != candidates
        if let i = words.firstIndex(where: { $0.text == candidate.text }) {
            guard words[i] == candidate else { return false }
            if words[i].reading != .unspecified { promoted = words[i] }
            words.remove(at: i)
        } else {
            guard candidate.reading != .unspecified else { return false }
        }
        words.insert(promoted, at: 0)
        if mixed {
            if let i = candidates.firstIndex(where: { $0.text == promoted.text }) {
                guard candidates[i] == promoted else { return false }
                candidates.remove(at: i)
            }
            candidates.insert(promoted, at: 0)
        } else {
            candidates = words
        }
        unfiltered = Conversion(markedText: primary.markedText, candidates: words, match: primary.match,
                                protectsFirst: true)
        invalidateRows()
        return true
    }

    public func annotation(for item: Candidate) -> String? {
        (engine as? any CandidateRefining)?.annotation(for: item, category: category)
    }

    private var selectedParts = [(code: String, text: String, verbatim: Bool)]()
    private var prefix: String { selectedParts.isEmpty ? "" : selectedParts.map(\.text).joined() }
    private var original: String { selectedParts.isEmpty ? raw : selectedParts.map(\.code).joined() + raw }
    private var nextDoubleQuoteOpens = true
    private var nextSingleQuoteOpens = true
    private var afterDigit = false
    // Keep the tentative full stop out of candidate spans and learning.
    // A following letter instead extends the same marked range as plain text.
    private var pendingPeriod: String?
    private var literalStart: Int?
    public var isLiteral: Bool { literalStart != nil }
    public var hasPendingPeriod: Bool { pendingPeriod != nil }

    public init(engine: any ConversionEngine, pageSize: Int = 7, suggestions: (any CandidateMixing)? = nil) {
        self.suggestions = suggestions
        self.engine = engine
        incremental = (engine as? any IncrementalConversionEngine)?.makeIncrementalConverter()
        isWordCompletion = engine.isWordCompletion
        self.pageSize = min(9, max(1, pageSize))
    }

    @discardableResult public func reset() -> InputResult {
        if !context.isEmpty, let local = incremental as? any ContextualIncrementalConverter {
            local.resetSpelling()
        } else { incremental?.reset() }
        lastChoice = nil
        pendingPeriod = nil
        literalStart = nil
        raw = ""
        selectedParts.removeAll(keepingCapacity: true)
        display = ""
        markedCaret = 0
        navigating = false
        editPoint = nil
        segmentEnd = nil
        unfiltered = nil
        beforeDemotion = nil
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

    /// Rebuild an active spelling after a privacy boundary. Even a previously
    /// resolved prefix may have come from a learned candidate. Restore its keys.
    public func reconvertOriginalSpelling() {
        guard isActive, !isWordCompletion else { return }
        let spelling = original
        let offset = spelling.count - raw.count
        let caret = editPoint.map { $0 + offset }
        raw = spelling
        selectedParts.removeAll(keepingCapacity: true)
        incremental?.reset()
        lastChoice = nil
        expanded = false
        if let literalStart {
            self.literalStart = literalStart + offset
            editPoint = caret
            segmentEnd = nil
            display = raw
            markedCaret = raw.prefix(caret ?? raw.count).utf16.count
        } else {
            _ = refresh(caret: caret)
        }
    }

    private func refresh(afterDeletion: Bool = false, caret: Int?) -> InputResult {
        guard isActive else { return reset() }
        segmentEnd = nil
        editPoint = caret
        navigating = false
        let conversion: Conversion
        if raw.isEmpty { conversion = Conversion(markedText: "", candidates: []) }
        else if isWordCompletion { conversion = engine.convert(raw) }
        else if raw.contains(where: \.isSpellingSeparator) { conversion = convertWithSeparators(raw) }
        else if selectedParts.last?.code.last?.isNumber == true { conversion = engine.convert(raw, context: .afterNumber) }
        else { conversion = contextualConversion(raw, afterDeletion: afterDeletion) }
        unfiltered = conversion
        tone = 0
        // The Emoji browser is a live search. Editing a query should update
        // its first row, even if the phonetic engine has no match at all.
        if expanded, category == .emoji, !raw.isEmpty, refine(tone: 0, category: .emoji) {
            navigating = true
            return .refresh
        }
        category = .frequency
        publish(conversion)
        if candidates.isEmpty { expanded = false }
        return .refresh
    }

    public func supportsCategory(_ category: CandidateCategory) -> Bool {
        guard let original = unfiltered, let engine = engine as? any CandidateRefining else { return false }
        return !engine.refine(source(original, for: category), tone: tone, category: category).candidates.isEmpty
    }

    // A forced Emoji choice replaces exactly the active raw segment. The
    // marked spelling can include spaces, corrected syllables or a suffix
    // outside the user's explicitly narrowed selection.
    private func source(_ original: Conversion, for category: CandidateCategory) -> Conversion {
        guard category == .emoji else { return original }
        let query = segmentEnd.map { String(raw.prefix($0)) } ?? raw
        return Conversion(markedText: query, candidates: original.candidates, match: original.match)
    }

    private func refine(tone: Int, category: CandidateCategory) -> Bool {
        guard let original = unfiltered, let engine = engine as? any CandidateRefining else { return false }
        var refined = engine.refine(source(original, for: category), tone: tone, category: category)
        if category == .emoji {
            let marked = tone == 0 ? original.markedText : engine.refine(original, tone: tone, category: .frequency).markedText
            refined = Conversion(markedText: marked, candidates: refined.candidates, match: original.match)
        }
        // A number separates readings. If the assembled sentence has the
        // wrong first tone, offer the first reading on its own instead.
        if tone != 0, refined.candidates.isEmpty, category == .frequency,
           let boundary = raw.firstIndex(where: \.isNumber), boundary != raw.startIndex {
            let head = engine.convert(String(raw[..<boundary]))
            let matches = engine.refine(head, tone: tone, category: category)
            refined = Conversion(markedText: refined.markedText, candidates: matches.candidates)
        }
        // Keep the requested tone even when that tone has no candidates.
        // The next Tab continues from the visible mark instead of skipping it.
        if category == .frequency && refined.candidates.isEmpty && tone != 0
            && refined.markedText == original.markedText { return false }
        self.category = category
        self.tone = tone
        publish(refined)
        return true
    }

    private func previousBoundary() -> Int? {
        guard let source = unfiltered else { return nil }
        let syllables = source.markedText.split(separator: " ")
        guard syllables.joined().count == raw.count else { return nil }
        var length = 0
        let end = editPoint ?? raw.count
        for syllable in syllables {
            if length + syllable.count >= end { break }
            length += syllable.count
        }
        return length
    }

    private func setSegment(end: Int) -> InputResult {
        guard end > 0, end < raw.count else {
            return refresh(caret: end == 0 ? 0 : nil)
        }
        let code = String(raw.prefix(end))
        let left = code.contains(where: \.isSpellingSeparator)
            ? convertWithSeparators(code) : contextualConversion(code, afterDeletion: true)
        // Preserve already recognized syllable boundaries. A stand-alone
        // prefix or suffix need not be in the lexicon (e.g. half a phrase).
        var spelling = unfiltered?.markedText ?? raw
        let split = spelling.firstIndexAfterCode(end)
        if split < spelling.endIndex, spelling[split] != " " {
            let rest = String(raw.dropFirst(end))
            let right = rest.contains(where: \.isSpellingSeparator)
                ? convertWithSeparators(rest) : engine.convert(rest)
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
        let result = refresh()
        if candidates.isEmpty, let previous {
            let start = previous.firstIndexAfterCode(count)
            let suffix = previous[start...].drop(while: { $0 == " " })
            if suffix.filter({ $0 != " " }) == raw { display = prefix + suffix }
        }
        markedCaret = pinBoundary ? prefix.utf16.count : display.utf16.count
        return result
    }

    private func restoreDefaultIfEmpty() {
        // Empty category pages still have a default candidate in the
        // frequency list. A genuinely unconvertible spelling stays literal.
        if candidates.isEmpty && category != .frequency {
            _ = refine(tone: tone, category: .frequency)
        }
    }

    private func confirmCandidate() -> InputResult {
        restoreDefaultIfEmpty()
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

    private func undoSelection(restoreCaret: Bool = false) -> InputResult {
        guard let last = selectedParts.popLast() else { return .refresh }
        raw = last.code + raw
        return refresh(caret: restoreCaret ? last.code.count : nil)
    }

    private func finish(_ result: String) -> InputResult {
        let text = pendingPeriod.map { result + $0 } ?? result
        reset()
        return .commit(text)
    }

    /// Focus loss always preserves spelling, even when Return would choose a word.
    public func endComposition() -> InputResult {
        isActive ? finish(prefix + raw) : .pass
    }

    /// Describes a real selection during the last handle call, even when
    /// finish() has already reset the list. Never retain the spelling or text.
    public struct Choice {
        public let index: Int
        public let match: Conversion.Match
        public let initials: Int
        public let english, filtered, segment, assembled, completePair: Bool
    }
    public private(set) var lastChoice: Choice?

    private func choose(_ index: Int) -> InputResult {
        guard candidates.indices.contains(index) else { return .refresh }
        let candidate = candidates[index]
        let match = unfiltered?.match ?? .fallback
        var initials = 0
        if match == .abbreviated, let marked = unfiltered?.markedText {
            let syllables = marked.split(separator: " ")
            if syllables.allSatisfy({ $0.utf8.count == 1 }) { initials = syllables.count }
        }
        let length = raw.count
        let choice = Choice(index: index, match: match, initials: initials,
                            english: isWordCompletion || (candidate.isSupplementary && candidate.text.utf8.allSatisfy { $0 < 128 }),
                            filtered: tone != 0 || category != .frequency,
                            segment: candidate.consumed < length, assembled: !selectedParts.isEmpty || pendingPeriod != nil,
                            completePair: candidates[0].consumed == length && !candidate.isSupplementary && !candidates[0].isSupplementary)
        defer { lastChoice = choice }
        if pendingPeriod != nil, candidate.consumed < raw.count {
            pendingPeriod = nil
            return finish(prefix + candidate.text + raw.dropFirst(candidate.consumed) + ".")
        }
        if candidate.consumed < raw.count {
            // A confirmed Emoji segment leaves the suffix in normal pinyin.
            if category == .emoji { category = .frequency }
            return takePrefix(candidate.consumed, as: candidate.text, verbatim: candidate.isSupplementary)
        }
        let final = prefix + candidate.text
        let input = original
        if allowsSelectionLearning, !candidate.isSupplementary, !input.contains(where: \.isSpellingSeparator),
           !selectedParts.contains(where: \.verbatim) {
            if let onSelection { onSelection(input, final) }
            else { engine.recordSelection(input: input, text: final) }
        }
        return finish(final)
    }

    private func insertSpelling(_ c: Character) -> InputResult {
        if let offset = editPoint, offset < raw.count {
            raw.insert(c, at: raw.index(raw.startIndex, offsetBy: offset))
            return refresh(caret: offset + 1)
        }
        raw.append(c)
        return refresh()
    }

    private func markPeriod(_ text: String) -> InputResult {
        if let offset = editPoint, offset < raw.count, let c = text.first {
            guard original.count < 127 else { return appendLiteral(".") }
            return insertSpelling(c)
        }
        if editPoint != nil || tone != 0 { _ = refresh() }
        pendingPeriod = text
        navigating = false
        selection = 0
        display += " " + text
        markedCaret = display.utf16.count
        return .refresh
    }

    // Literal ranges still belong to IMK. Passing editing keys through
    // to the client can replace the entire marked range with a control byte.
    private func showLiteral(caret: Int?) -> InputResult {
        if raw.isEmpty {
            literalStart = nil
            return refresh()
        }
        if raw.utf8.count >= 512 { return endComposition() }
        editPoint = caret
        display = prefix + raw
        markedCaret = caret.map { prefix.utf16.count + raw.prefix($0).utf16.count } ?? display.utf16.count
        return .refresh
    }

    private func appendLiteral(_ text: String) -> InputResult {
        if literalStart == nil {
            literalStart = editPoint ?? raw.count
            if pendingPeriod != nil { raw.append(".") }
            pendingPeriod = nil
            candidates = []
            beforeDemotion = nil
            selection = 0
            invalidateRows()
            expanded = false
            navigating = false
            tone = 0
            category = .frequency
            unfiltered = nil
        } else if let offset = editPoint, let start = literalStart, offset <= start {
            literalStart = start + text.count
        }
        segmentEnd = nil
        if let offset = editPoint, offset < raw.count {
            raw.insert(contentsOf: text, at: raw.index(raw.startIndex, offsetBy: offset))
            return showLiteral(caret: offset + text.count)
        }
        raw += text
        return showLiteral(caret: nil)
    }

    // Moving across a dot disambiguates it as part of an address.
    private func editAddress(_ key: InputKey) -> InputResult {
        let end = editPoint ?? raw.count + (pendingPeriod == nil ? 0 : 1)
        let start = raw.firstIndex { $0 == "。" || $0 == "." }.map { raw.distance(from: raw.startIndex, to: $0) } ?? raw.count
        let previous = pendingPeriod != nil ? raw.count : previousBoundary() ?? 0
        raw = String(raw.map { $0 == "。" ? "." : $0 })
        _ = appendLiteral("")
        literalStart = start
        let offset: Int
        switch key {
        case .shortenSegment, .move(-1): offset = previous
        case .move(1): offset = min(raw.count, end + 1)
        case .startOfSpelling: offset = 0
        default: offset = end
        }
        segmentEnd = offset > 0 && offset < raw.count ? offset : nil
        return showLiteral(caret: offset == raw.count ? nil : offset)
    }

    private func editLiteral(_ key: InputKey, start: Int) -> InputResult {
        let point = editPoint ?? raw.count
        switch key {
        case .character(let c):
            if !c.isASCII || c.isLetter || c.isNumber || c == "'" || engine.spellingSymbol(c) != nil {
                return appendLiteral(String(c))
            }
            return finish(prefix + raw + punctuation(c))
        case .literal(let text): return appendLiteral(text)
        case .keypadDecimal: return appendLiteral(".")
        case .cancel: return reset()
        case .deleteSyllable:
            guard point > 0 else { return .refresh }
            if point == raw.count { return reset() }
            raw.removeFirst(point)
            literalStart = max(0, start - point)
            segmentEnd = nil
            return showLiteral(caret: 0)
        case .deleteForward, .backspace:
            let index = point - (key == .backspace ? 1 : 0)
            guard index >= 0 && index < raw.count else { return .refresh }
            raw.remove(at: raw.index(raw.startIndex, offsetBy: index))
            let caret = index == raw.count ? nil : index
            segmentEnd = nil
            if index == start || raw.isEmpty {
                literalStart = nil
                return refresh(afterDeletion: true, caret: caret)
            }
            if index < start { literalStart = start - 1 }
            return showLiteral(caret: caret)
        case .startOfSpelling, .move(-1), .shortenSegment:
            segmentEnd = nil
            return showLiteral(caret: 0)
        case .move(1):
            let offset = min(point + 1, raw.count)
            segmentEnd = offset < raw.count ? offset : nil
            return showLiteral(caret: segmentEnd)
        case .endOfSpelling, .endKey:
            segmentEnd = nil
            return showLiteral(caret: nil)
        case .enter where segmentEnd != nil:
            segmentEnd = nil
            return .refresh
        case .space, .enter, .structureShortcut: return endComposition()
        default: return .refresh
        }
    }

    private func punctuation(_ c: Character) -> String {
        guard usePunctuation, let symbol = engine.punctuation(c) else { return String(c) }
        if symbol == "“" {
            defer { nextDoubleQuoteOpens.toggle() }
            return nextDoubleQuoteOpens ? symbol : "”"
        }
        if symbol == "‘" {
            defer { nextSingleQuoteOpens.toggle() }
            return nextSingleQuoteOpens ? symbol : "’"
        }
        return symbol
    }

    public func handle(_ key: InputKey, precedingDigit: Bool? = nil) -> InputResult {
        lastChoice = nil
        let wasDigit = precedingDigit ?? afterDigit
        afterDigit = false
        if let start = literalStart { return editLiteral(key, start: start) }
        switch key {
        case .shortenSegment, .startOfSpelling, .previousTone, .cycleTone, .move(1):
            if (pendingPeriod != nil && key != .move(1)) || (editPoint != nil && raw.contains(where: { $0 == "." || $0 == "。" })) {
                return editAddress(key)
            }
        default: break
        }
        if pendingPeriod != nil {
            switch key {
            case .backspace, .deleteSyllable:
                pendingPeriod = nil
                return refresh()
            case .character(let c) where c.isLetter || c == "." || c == "'": return appendLiteral(String(c))
            case .literal(let digit): return appendLiteral(digit)
            case .keypadDecimal: return appendLiteral(".")
            default: break
            }
        }
        if key == .keypadDecimal { return isActive && !isWordCompletion ? markPeriod(".") : .pass }
        if case .character(let c) = key {
            if engine.accepts(c, after: raw) {
                let input = original
                // Only the final part of a long composition needs to
                // distinguish letters from separators and literal digits.
                if input.utf8.count >= 64 {
                    let length = input.count
                    if length >= 127 || (c != "'" && length >= 64 && input.lazy.filter({ $0 != "'" && !$0.isSpellingSeparator }).prefix(64).count == 64) {
                        return appendLiteral(String(c))
                    }
                }
                return insertSpelling(c)
            }
            if isActive {
                switch c {
                case "1"..."9":
                    guard let digit = c.wholeNumberValue else { return .pass }
                    return digit <= currentRow.count ? choose(pageStart + digit - 1) : .refresh
                case "=", "]":
                    if !isWordCompletion { return handle(.page(1)) }
                case "[", "-":
                    if !isWordCompletion && (c == "[" || expanded || navigating) {
                        return handle(.page(-1))
                    }
                default: break
                }
                if let action = engine.spellingSymbol(c) {
                    switch action {
                    case .literal: return appendLiteral(String(c))
                    case .period:
                        if raw.last?.isNumber == true { return appendLiteral(".") }
                        return markPeriod(usePunctuation ? engine.punctuation(c) ?? "." : ".")
                    }
                }
            }
            afterDigit = c.isNumber
            if wasDigit && (c == "." || c == ":") && !isActive { return .pass }
            let symbol = c == ":" && raw.last?.isNumber == true ? ":" : punctuation(c)
            if isActive {
                restoreDefaultIfEmpty()
                let tail: String
                if candidates.indices.contains(selection) {
                    let selected = candidates[selection]
                    tail = selected.text + raw.dropFirst(selected.consumed)
                } else {
                    tail = raw
                }
                let period = pendingPeriod ?? ""
                pendingPeriod = nil
                return finish(prefix + tail + period + symbol)
            }
            return symbol == String(c) ? .pass : .commit(symbol)
        }
        if case .literal(let text) = key {
            guard text.count == 1, let c = text.first, c.isASCII && c.isNumber else { return .refresh }
            guard original.count < 127, original.filter(\.isNumber).count < 32 else { return appendLiteral(text) }
            return insertSpelling(c)
        }
        guard isActive else { return .pass }
        switch key {
        case .shortenSegment:
            guard let end = previousBoundary() else { return .refresh }
            return setSegment(end: end)
        case .structureShortcut:
            if refine(tone: tone, category: .structure) { expanded = true }
        case .undoSelection: return undoSelection()
        case .startOfSpelling:
            if selectedParts.isEmpty || editPoint != nil { return refresh(caret: 0) }
        case .endOfSpelling:
            if editPoint == nil { markedCaret = display.utf16.count }
        case .endKey:
            if editPoint != nil { return refresh() }
            if !selectedParts.isEmpty { return .refresh }
            markedCaret = display.utf16.count
        case .cycleTone, .previousTone:
            if unfiltered?.match == .stroke { return .refresh }
            if candidates.first?.isSupplementary == true && !expanded { return .refresh }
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
        case .deleteForward:
            guard let offset = editPoint, offset < raw.count else { return .refresh }
            raw.remove(at: raw.index(raw.startIndex, offsetBy: offset))
            return refresh(afterDeletion: true, caret: offset)
        case .deleteSyllable:
            if raw.isEmpty { return undoSelection() }
            guard let start = previousBoundary() else { return .refresh }
            let end = editPoint ?? raw.count
            if end == 0 { return undoSelection(restoreCaret: true) }
            if start == 0 && editPoint == nil { return reset() }
            guard end > start else { return .refresh }
            raw.removeSubrange(raw.index(raw.startIndex, offsetBy: start)..<raw.index(raw.startIndex, offsetBy: end))
            return refresh(afterDeletion: true, caret: editPoint == nil ? nil : start)
        case .backspace:
            if raw.isEmpty { return undoSelection() }
            if let offset = editPoint {
                guard offset > 0 else { return undoSelection(restoreCaret: true) }
                raw.remove(at: raw.index(raw.startIndex, offsetBy: offset - 1))
                return refresh(afterDeletion: true, caret: offset - 1)
            }
            raw.removeLast()
            return refresh(afterDeletion: true)
        case .space: return confirmCandidate()
        case .move(let delta):
            if let editPoint, !navigating, delta == 1 {
                return setSegment(end: min(raw.count, editPoint + 1))
            }
            navigating = true
            selection = max(0, min(candidates.count - 1, selection + delta))
        case .page(let direction):
            navigating = true
            if layoutRows.isEmpty {
                let start = pageStart + direction * pageSize
                if candidates.indices.contains(start) {
                    // Fixed-width Emoji rows need no per-entry hit map.
                    let column = category == .emoji ? selection - pageStart : 0
                    selection = min(candidates.count - 1, start + column)
                }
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
        case .character, .keypadDecimal, .literal: break
        }
        return .refresh
    }
}

private extension Character {
    var isSpellingSeparator: Bool { isNumber || self == "." || self == "。" }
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
