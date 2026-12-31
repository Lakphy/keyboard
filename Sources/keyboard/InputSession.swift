import AppKit
import KeyboardCore
import KeyboardDiagnostics
import KeyboardPinyin
import KeyboardEnglish
import KeyboardPreferences

@MainActor protocol TextClient: AnyObject {
    func mark(_ text: NSAttributedString, caret: Int)
    func insert(_ text: String)
    var selection: NSRange { get }
    var markedSelection: NSRange { get }
    var secureInput: Bool { get }
    var caretRect: NSRect { get }
    var clientLevel: Int { get }
    var followsDigit: Bool? { get }
    var inputScenario: InputScenario { get }
}

extension TextClient {
    var inputScenario: InputScenario { .general }
}

// Swift's isNumber also includes characters such as 一, 两 and 十.
extension Character {
    var isDecimalDigit: Bool { unicodeScalars.count == 1 && unicodeScalars.first?.properties.numericType == .decimal }
}

let insertion = NSRange(location: NSNotFound, length: 0)

/// The display task and its optional model task share one monotonic timeline.
/// Keep them independent so even a non-cooperative model cannot delay the row.
@MainActor protocol PredictionScheduler {
    var now: ContinuousClock.Instant { get }
    func sleep(until deadline: ContinuousClock.Instant) async throws
    func schedule(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never>
}

private struct LivePredictionScheduler: PredictionScheduler {
    var now: ContinuousClock.Instant { .now }
    func sleep(until deadline: ContinuousClock.Instant) async throws {
        try await Task.sleep(until: deadline, clock: .continuous)
    }
    func schedule(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        Task { await work() }
    }
}

@MainActor final class InputSession {
    private(set) var composition: Composition
    private let pinyin: Composition
    private let english: Composition
    private let completions: EnglishEngine
    private let engine: PinyinEngine
    private let panel: CandidatePanel
    private let preferences: PreferenceStore
    private let runtime: Runtime
    private let usage: SessionDiagnostics
    private var learningRevision: UInt64
    private weak var client: (any TextClient)?
    // Only keyboard's own confirmed characters can enter pinyin.context.
    // Between compositions tie them to a collapsed UTF-16 insertion point
    // and a single owner of the shared panel. Never read surrounding text.
    private struct ContextAnchor: Equatable {
        let offset: Int
        let revision: UInt64
    }
    private var anchor: ContextAnchor?
    private var composingAfter: ContextAnchor?
    private var pendingSelection: (code: String?, text: String, rejected: String?)?
    private var cachedScenario: InputScenario?
    private var reverseLearning: (() -> Void)?
    private var sensitiveSequence = false
    private var isolatedSpelling = false
    private let predictionScheduler: any PredictionScheduler
    private var predictionTask: Task<Void, Never>?
    private var predictionWords: [String] = []
    private var rankedRevision: UInt64?
    private var forecastTask: Task<Void, Never>?
    private var spellingRanker: SpellingRanker?
    private var cadence = TypingCadence()
    private var interruptedNumber = false
    private var lastMarked = ""
    private var lastMarkedCaret = 0
    private var lastCaret: NSRect?
    // IMK owns a controller for the active text client. The window level is
    // stable for its activation; the caret can move on any keystroke.
    private var level: Int?
    private let deferPresentation: Bool
    private static let markedAttributes: [NSAttributedString.Key: Any] = [
        .underlineStyle: NSUnderlineStyle.single.rawValue,
        .underlineColor: NSColor.controlAccentColor,
        .markedClauseSegment: 0
    ]

    init(client: any TextClient, runtime: Runtime, deferPresentation: Bool = false,
         predictionScheduler: any PredictionScheduler = LivePredictionScheduler()) {
        self.predictionScheduler = predictionScheduler
        self.deferPresentation = deferPresentation
        self.runtime = runtime
        usage = SessionDiagnostics(runtime.diagnostics)
        learningRevision = runtime.learningRevision
        self.client = client
        engine = runtime.engine
        pinyin = Composition(engine: runtime.engine, suggestions: runtime.english)
        completions = runtime.english
        english = Composition(engine: runtime.english)
        composition = pinyin
        panel = runtime.panel
        preferences = runtime.preferences
        pinyin.onSelection = { [weak self] code, text in
            self?.pendingSelection = (code, text, nil)
        }
    }

    private func bindPersonalContext() {
        guard preferences.learningEnabled, preferences.enhancedLearning, !sensitiveSequence, !isolatedSpelling else { return }
        let scenario: InputScenario
        if preferences.separateScenarios {
            // One lookup per activation. The client returns only a category.
            scenario = cachedScenario ?? client?.inputScenario ?? .general
            guard learningRevision == runtime.learningRevision else { return }
            cachedScenario = scenario
        } else {
            scenario = .general
        }
        runtime.bindLearning(to: self, scenario: scenario)
    }

    func handle(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        // Modified Tab, selection shortcuts and editor commands must never
        // navigate a prediction, even after the user has pressed plain Tab.
        if anchor != nil && !event.modifierFlags.intersection([.command, .control, .option, .capsLock, .shift]).isEmpty {
            clearContext()
        }
        let handled = handleKeyDown(event)
        if !handled { clearContext() }
        return handled
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        guard flags.intersection([.command, .control]).isEmpty else { return false }
        if flags.contains(.option) {
            if flags.contains(.shift), event.keyCode == 4 {
                if !event.isARepeat { preferences.chinesePunctuation.toggle() }
                return true
            }
            if event.keyCode == 48 {
                return !composition.isWordCompletion && send(flags.contains(.shift) ? .previousTone : .cycleTone)
            }
            if !flags.contains(.shift), let raw = event.charactersIgnoringModifiers, raw.count == 1, let c = raw.first,
               c.isASCII && c.isNumber {
                return send(.literal(raw))
            }
            // Preserve the keyboard layout's Option symbols. During composition
            // they confirm the current candidate, just like ordinary punctuation.
            if !flags.contains(.shift), event.keyCode == 41, preferences.chinesePunctuation,
               !composition.isWordCompletion { return send(.character("…")) }
            if !composition.isActive, !flags.contains(.shift), preferences.chinesePunctuation {
                if event.keyCode == 33 { return send(.character("\"")) }
                if event.keyCode == 30 { return send(.character("'")) }
            }
            if composition.isActive, !composition.isWordCompletion {
                if event.keyCode == 39 { commitRaw(); return true }
                if !flags.contains(.shift), let raw = event.charactersIgnoringModifiers, raw.count == 1,
                   let c = raw.first, "=[]".contains(c) { return send(.character(c)) }
                if let text = event.characters, text.count == 1, let symbol = text.first,
                   !symbol.isASCII, symbol.isSymbol || symbol.isPunctuation {
                    return send(.character(symbol))
                }
            }
            // IMK can deliver navigation as a control character. With a
            // marked range, letting it pass replaces the spelling in TextEdit.
            guard composition.isActive else { return false }
            switch event.keyCode {
            case 51: return send(.deleteSyllable)
            case 36, 76, 53, 115...117, 119, 121, 123...126: break
            default: return false
            }
        }
        if flags.contains(.capsLock) {
            commitRaw()
            return false
        }
        let key: InputKey
        switch event.keyCode {
        case 36, 76: key = .enter
        case 65: key = composition.isWordCompletion ? .character(".") : .keypadDecimal
        case 49: key = flags.contains(.shift) && !composition.isWordCompletion ? .structureShortcut : .space
        case 51: key = flags.contains(.shift) && !composition.isWordCompletion ? .endOfSpelling : .backspace
        case 53: key = .cancel
        case 115: key = .startOfSpelling
        case 117: key = .deleteForward
        case 119: key = .endKey
        case 123: key = .move(-1)
        case 124: key = .move(1)
        case 126: key = composition.expanded && composition.rowIndex == 0 ? .toggleExpansion : .page(-1)
        case 125: key = composition.expanded ? .page(1) : .toggleExpansion
        case 116, 121:
            guard composition.expanded else { return composition.isActive }
            key = .page(event.keyCode == 116 ? -1 : 1)
        case 48:
            if composition.isWordCompletion {
                if flags.contains(.shift) { return send(.move(-1)) }
                let chosen = !composition.navigating && composition.candidates.count > 1 ? 1 : composition.selection
                return send(.select(chosen), tab: true)
            }
            let backwards = flags.contains(.shift)
            if composition.expanded {
                let categories = CandidateCategory.allCases
                let next = (composition.category.rawValue + (backwards ? -1 : 1) + categories.count) % categories.count
                key = .categorize(categories[next])
            } else {
                key = backwards ? .previousTone : .cycleTone
            }
        default:
            guard let text = event.characters else { return false }
            if text.count == 1, let c = text.first, let ascii = c.asciiValue, (33...126).contains(ascii) {
                key = .character(flags.contains(.shift) && c.isLowercase ? Character(c.uppercased()) : c)
            } else {
                // A layout may supply an already converted punctuation glyph.
                // Passing it on would let the client overwrite the marked range.
                guard let mapped = Self.punctuationKeys[event.keyCode] else { return false }
                let c = flags.contains(.shift) ? mapped.shifted : mapped.normal
                guard engine.punctuation(c) == text || (c == "\"" && text == "”") || (c == "'" && text == "’")
                    else { return false }
                if send(.character(c)) { return true }
                // For decimals and half-width mode the client would otherwise
                // insert the converted glyph instead of the plain key.
                return apply(.commit(String(c)))
            }
        }
        return send(key)
    }

    private static let punctuationKeys: [UInt16: (normal: Character, shifted: Character)] = [
        18: ("1", "!"), 21: ("4", "$"), 22: ("6", "^"), 25: ("9", "("), 29: ("0", ")"),
        27: ("-", "_"), 33: ("[", "{"), 30: ("]", "}"), 39: ("'", "\""), 41: (";", ":"),
        42: ("\\", "|"), 43: (",", "<"), 44: ("/", "?"), 47: (".", ">"), 50: ("`", "~")
    ]

    @discardableResult func send(_ key: InputKey, tab: Bool = false) -> Bool {
        pendingSelection = nil
        defer { pendingSelection = nil }
        let policyChanged = learningRevision != runtime.learningRevision
        if policyChanged || (composingAfter.map { $0.revision != panel.revision } ?? false) {
            clearContext()
            cachedScenario = nil
            learningRevision = runtime.learningRevision
        }
        let secure = (usage.recorder.enabled || preferences.learningEnabled || runtime.predictor != nil
            || engine.candidatePreferences.hasDemotions) && client?.secureInput != false
        if secure {
            clearContext()
            sensitiveSequence = true
        }
        // An existing row can outlive a change to the learning policy or a
        // transition into secure input. Never commit it or learn it back.
        let invalidate = !isolatedSpelling && pinyin.isActive && (policyChanged || sensitiveSequence)
        isolatedSpelling = isolatedSpelling || invalidate || sensitiveSequence
        usage.begin(composing: composition.isActive, continuing: anchor != nil, secure: isolatedSpelling)
        pinyin.allowsSelectionLearning = !isolatedSpelling
        // IMK calls can re-enter through another client. Never leave the
        // shared engine suppressed when control returns to the outer client.
        let previousSuppression = engine.suppressPersonalization
        engine.suppressPersonalization = isolatedSpelling
        defer {
            engine.suppressPersonalization = previousSuppression
            if !pinyin.isActive { isolatedSpelling = false }
        }
        if invalidate {
            panel.dismiss(for: self)
            pinyin.reconvertOriginalSpelling()
            // A click or digit refers to the old row, not the rebuilt one.
            switch key {
            case .select, .highlight, .scrollTo: return apply(.refresh)
            case .character(let c) where c.isNumber && !pinyin.isLiteral: return apply(.refresh)
            default: break
            }
        }
        bindPersonalContext()
        // Backspace belongs to the document. Withdraw only the latest
        // confirmation, at its original collapsed caret, without eating it.
        if key == .backspace, reverseLearning != nil, preferences.learningEnabled,
           !composition.isActive, isAtAnchor {
            reverseLearning?()
        }
        reverseLearning = nil
        if anchor != nil, !composition.isActive, handlePrediction(key) { return true }
        if composition.isLiteral {
            composition.usePunctuation = !composition.isWordCompletion && preferences.chinesePunctuation
            let result = composition.handle(key)
            if key == .enter, case .commit = result { usage.record(.rawReturn) }
            return apply(result)
        }
        // Shift starts one English word. Subsequent letters keep their own
        // case, including after Shift is released. Never flush a second
        // capital as a separate word.
        if case .character(let c) = key, c.isASCII, c.isUppercase, !composition.isWordCompletion,
           !composition.hasPendingPeriod {
            if pinyin.isActive {
                let raw = pinyin.raw
                if !pinyin.navigating, !pinyin.expanded, pinyin.markedCaret == pinyin.display.utf16.count,
                   pinyin.display.filter({ $0 != " " }) == raw,
                   completions.recognizesMixedCase(raw + String(c)) {
                    // The same marked range now belongs to the English word.
                    pinyin.reset()
                    for letter in raw { _ = english.handle(.character(letter)) }
                } else {
                    commitRaw()
                }
            }
            composition = english
        }
        composition.usePunctuation = !composition.isWordCompletion && preferences.chinesePunctuation
        // choose() resets the composition on commit. Preserve the actual slot
        // for the closing image, even when it differs from the current focus.
        var confirmation = composition.selection
        if case .select(let index) = key { confirmation = index }
        if composition.isActive, case .character(let c) = key,
           c.isASCII, let number = c.wholeNumberValue {
            if number == 0 || number > composition.visibleDigitCount
                || (composition.isWordCompletion && composition.candidates.count == 1) {
                return apply(composition.handle(.literal(String(c))))
            }
            confirmation = composition.pageStart + number - 1
        }
        if composition.isActive && !composition.isWordCompletion {
            switch key {
            case .move(-1) where composition.selection == 0 && composition.category == .frequency:
                return apply(composition.handle(.shortenSegment))
            case .character("="), .character("]"), .page(1):
                if !composition.expanded && !composition.candidates.isEmpty {
                    usage.record(.expanded)
                    return apply(composition.handle(.toggleExpansion))
                }
            default: break
            }
        }
        // Snapshot before a commit resets the composition's navigation state.
        let editing = !composition.navigating && !composition.expanded
        // Only these two keys need a one-character lookup. Cursor moves,
        // pasted numbers and deletions make the last keystroke unreliable.
        let numericContext = !composition.isActive && composition.usePunctuation
            && (key == .character(".") || key == .character(":"))
        let precedingDigit = numericContext ? (interruptedNumber ? false : client?.followsDigit) : nil
        switch key {
        case .move, .backspace, .deleteForward, .cancel, .startOfSpelling, .endKey:
            interruptedNumber = true
        case .character: interruptedNumber = false
        default: break
        }
        let confirmed = composition === pinyin && composition.isActive && key.confirmsCandidate
        if confirmed, preferences.learningEnabled, composition.candidates.indices.contains(confirmation),
           Self.isSensitive(pinyin.context + composition.candidates[confirmation].text) {
            pinyin.allowsSelectionLearning = false
        }
        let wasExpanded = composition.expanded
        // Keep this separate from optional diagnostic samples. Only compare
        // two whole, unfiltered candidates for the same confirmed spelling.
        let alternateHead = confirmed && confirmation > 0 && preferences.learningEnabled
            && preferences.enhancedLearning && !sensitiveSequence ? composition.candidates.first?.text : nil
        let first: String?
        if confirmed, confirmation > 0, usage.active, usage.recorder.captureChoices,
           composition.candidates.indices.contains(confirmation), let head = composition.candidates.first,
           !Self.isSensitive(head.text), engine.isDictionaryPair(input: composition.raw, first: head.text,
                                                                chosen: composition.candidates[confirmation].text) {
            first = head.text
        } else { first = nil }
        let start: UInt64?
        if usage.active, case .character(let c) = key, c.isASCII, c.isLetter {
            start = DispatchTime.now().uptimeNanoseconds
        } else { start = nil }
        let result = composition.handle(key, precedingDigit: precedingDigit)
        // A fresh, editable row is the only place a cached score may be used.
        // In particular space, digits, clicks, editing and navigation always
        // resolve the very same candidates that the user saw.
        if let spellingRanker, composingAfter != nil, composition === pinyin,
           result == .refresh, case .character(let c) = key, c.isASCII && c.isLowercase,
           !isolatedSpelling, learningRevision == runtime.learningRevision, runtime.predictor != nil {
            spellingRanker.apply(to: pinyin, engine: engine)
        }
        usage.measure(.conversion, start: start)
        if let alternateHead, let choice = composition.lastChoice, choice.index == confirmation,
           choice.completePair, !choice.english, !choice.assembled, !choice.segment, !choice.filtered,
           case .commit(let word) = result, pendingSelection?.text == word, alternateHead != word,
           !Self.isSensitive(pinyin.context + alternateHead) {
            pendingSelection?.rejected = alternateHead
        }
        if start != nil, result == .refresh, composition.candidates.isEmpty { usage.record(.emptyList) }
        usage.interaction(key, result: result, expanded: composition.expanded, wasExpanded: wasExpanded)
        if usage.active, confirmed, case .commit(let text) = result, Self.isSensitive(pinyin.context + text) {
            usage.suppress()
        }
        let choice = usage.confirmation(composition.lastChoice, key: key, tab: tab, result: result,
                                        context: !composition.context.isEmpty,
                                        first: first)
        if !composition.expanded && composition.selection >= composition.pageSize
            && composition.candidates.indices.contains(composition.selection) {
            usage.record(.expanded)
            return apply(composition.handle(.toggleExpansion))
        }
        return apply(result, confirmation: confirmation, inlineEdit: editing && key.isTypingKey,
                     confirmed: confirmed, feedback: choice)
    }

    func commitRaw() {
        if pinyin.isActive, !isolatedSpelling,
           learningRevision != runtime.learningRevision || sensitiveSequence || client?.secureInput != false {
            let previous = engine.suppressPersonalization
            engine.suppressPersonalization = true
            pinyin.reconvertOriginalSpelling()
            engine.suppressPersonalization = previous
        }
        isolatedSpelling = false
        clearContext()
        cadence = TypingCadence()
        _ = apply(composition.endComposition(), forced: true)
    }

    func hide() {
        clearContext()
        cachedScenario = nil
        cadence = TypingCadence()
        interruptedNumber = false
        level = nil
        panel.dismiss(for: self)
    }

    private func clearContext() {
        predictionWords = []
        resetForecast()
        runtime.endLearning(for: self)
        reverseLearning = nil
        pendingSelection = nil
        usage.resetContext()
        composingAfter = nil
        sensitiveSequence = false
        if anchor != nil {
            predictionTask?.cancel()
            predictionTask = nil
            anchor = nil
            if panel.predictions(for: self) != nil { panel.dismiss(for: self) }
        }
        if !pinyin.context.isEmpty { pinyin.context = "" }
    }

    // Both ends of a learned pair must be real, adjacent confirmations. Check
    // the live marked span before the host replaces it. A prediction has no
    // marked text, so its collapsed insertion point must still be unchanged.
    private func confirmedOffset(in client: any TextClient, verifying: Bool) -> Int? {
        guard preferences.learningEnabled || runtime.predictor != nil || verifying, !isolatedSpelling else { return nil }
        let previous = composingAfter ?? anchor
        let revision = panel.revision
        let marked = client.markedSelection
        let selection = client.selection
        let start = previous?.offset ?? marked.location
        guard start >= 0, start != NSNotFound, start <= Int.max - lastMarkedCaret else { return nil }
        let valid = if anchor == nil {
            marked == NSRange(location: start, length: lastMarked.utf16.count)
                && selection == NSRange(location: start + lastMarkedCaret, length: 0)
        } else {
            marked.location == NSNotFound && selection == NSRange(location: start, length: 0)
        }
        guard valid, (previous?.revision ?? revision) == panel.revision, learningRevision == runtime.learningRevision,
              previous == (composingAfter ?? anchor), !client.secureInput else { return nil }
        return start
    }

    private static func isSensitive(_ text: String) -> Bool {
        LocalQwenRow.sensitive.contains { text.contains($0) }
    }

    private func remember(_ text: String, in client: any TextClient, after offset: Int?) {
        resetForecast()
        composingAfter = nil
        guard level != nil, !text.isEmpty, text.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }) else {
            clearContext()
            return
        }
        let combined = pinyin.context + text
        if sensitiveSequence || client.secureInput || ((preferences.learningEnabled || runtime.predictor != nil) && Self.isSensitive(combined)) {
            clearContext()
            sensitiveSequence = true
            return
        }
        guard !isolatedSpelling else { clearContext(); return }
        let revision = panel.revision
        let range = client.selection
        guard range.length == 0, range.location != NSNotFound, range.location >= text.utf16.count,
              level != nil, panel.revision == revision, learningRevision == runtime.learningRevision else {
            clearContext()
            return
        }
        if preferences.learningEnabled || runtime.predictor != nil {
            guard let offset, range.location - text.utf16.count == offset else { clearContext(); return }
        }
        if preferences.learningEnabled {
            bindPersonalContext()
            let selection = pendingSelection?.text == text ? pendingSelection : nil
            reverseLearning = engine.learnConfirmed(input: selection?.code, text: text, after: pinyin.context,
                                                    rejected: selection?.rejected)
        }
        pinyin.context = String(combined.suffix(48))
        anchor = ContextAnchor(offset: range.location, revision: revision)
        guard preferences.showPredictions else { return }
        // Do no model lookup or caret geometry work during rapid typing.
        // Keep the normal commit animation and the new row from overlapping.
        let scheduler = predictionScheduler
        let display = scheduler.now + .milliseconds(155)
        let lead: Duration = runtime.predictor?.isReady == true && pinyin.context.utf16.count >= 4
            ? .milliseconds(65) : .zero
        predictionTask?.cancel()
        predictionTask = scheduler.schedule { [weak self] in
            do { try await scheduler.sleep(until: display - lead) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.offerPredictions(at: display)
        }
    }

    private var isAtAnchor: Bool {
        guard let anchor, panel.revision == anchor.revision, client?.secureInput == false,
              learningRevision == runtime.learningRevision else { return false }
        // An IMK round trip can reenter the controller or deactivate it.
        return client?.selection == NSRange(location: anchor.offset, length: 0)
            && self.anchor == anchor && panel.revision == anchor.revision
    }

    private func resetForecast() {
        forecastTask?.cancel()
        forecastTask = nil
        spellingRanker = nil
    }

    private func cache(_ result: LocalForecast, after context: String, from predictor: any LocalContinuationPredictor) async {
        guard !result.scores.isEmpty, !Task.isCancelled else { return }
        // Cold dictionary pages must not stall an editor key on the main actor.
        let ranked = await SpellingRanker.prepare(scores: result.scores, lexicon: engine.lexicon)
        guard !Task.isCancelled, runtime.predictor === predictor,
              learningRevision == runtime.learningRevision, !sensitiveSequence, !isolatedSpelling,
              pinyin.context == context, (anchor ?? composingAfter)?.revision == panel.revision else { return }
        spellingRanker = ranked
    }

    // Fast typing can cancel the passive prediction strip before it even
    // starts scoring. Use that first letter to launch a context-only request
    // instead. Never look up the spelling on a background thread or transfer
    // a user's keystrokes, learning records or document contents to the model.
    private func forecastForTyping() {
        guard forecastTask == nil, let predictor = runtime.predictor, pinyin.context.utf16.count >= 2 else { return }
        forecastTask = predictionScheduler.schedule { [weak self, context = pinyin.context] in
            guard !Task.isCancelled, let self, self.runtime.predictor === predictor,
                  self.learningRevision == self.runtime.learningRevision,
                  self.composingAfter?.revision == self.panel.revision, self.pinyin.context == context,
                  !self.sensitiveSequence, !self.isolatedSpelling else { return }
            let result = await predictor.forecast(after: context, candidates: [], protectedPrefix: 2,
                                                  timeout: .milliseconds(75))
            await self.cache(result, after: context, from: predictor)
        }
    }

    private func offerPredictions(at display: ContinuousClock.Instant) async {
        guard let anchor, let client, !composition.isActive, preferences.showPredictions else { return }
        guard isAtAnchor else { clearContext(); return }
        let limit = preferences.automaticSizing ? 9 : preferences.pageSize
        bindPersonalContext()
        let start = usage.active ? DispatchTime.now().uptimeNanoseconds : nil
        var words = pinyin.predictions(after: pinyin.context, limit: limit)
        usage.measure(.prediction, start: start)
        guard !words.isEmpty else { usage.record(.predictionEmpty); return }
        // LocalQwenRow deliberately accepts Hanzi only. Hold presentation
        // choices outside the request and restore them only on a timely reply.
        if let predictor = runtime.predictor, pinyin.context.utf16.count >= 4,
           words.first?.unicodeScalars.first?.properties.isIdeographic == true {
            let scheduler = predictionScheduler
            if !predictor.isReady {
                predictor.prewarm()
            } else if scheduler.now < display {
                // A late prediction must never delay the first frame or replace
                // a row that the user has already seen. This task owns its own
                // cancellation and can be abandoned even if the GPU is stalled.
                let text = words.filter { $0.unicodeScalars.first?.properties.isIdeographic == true }
                let symbols = words.filter { $0.unicodeScalars.first?.properties.isIdeographic != true }
                let symbolSlot = words.firstIndex { $0.unicodeScalars.first?.properties.isIdeographic != true } ?? 1
                var enriched: [String]?
                let protectedPrefix = engine.protectedContinuationPrefix
                forecastTask = scheduler.schedule { [weak self, context = pinyin.context] in
                    guard !Task.isCancelled, self?.anchor == anchor, self?.isAtAnchor == true,
                          self?.runtime.predictor === predictor else { return }
                    let remaining = scheduler.now.duration(to: display)
                    guard remaining > .milliseconds(15) else { return }
                    let result = await predictor.forecast(after: context, candidates: text,
                                                          protectedPrefix: protectedPrefix, timeout: remaining)
                    guard !Task.isCancelled, scheduler.now < display else { return }
                    if !result.words.isEmpty {
                        var combined = result.words
                        combined.insert(contentsOf: symbols, at: min(symbolSlot, combined.count))
                        enriched = Array(combined.prefix(limit))
                    }
                    await self?.cache(result, after: context, from: predictor)
                }
                do { try await scheduler.sleep(until: display) } catch { return }
                guard !Task.isCancelled, self.anchor == anchor else { return }
                forecastTask?.cancel()
                if spellingRanker == nil { forecastTask = nil }
                if let enriched { words = enriched }
                guard !Task.isCancelled, self.anchor == anchor, runtime.predictor === predictor,
                      !composition.isActive, preferences.showPredictions, isAtAnchor else { return }
            }
        }
        guard !Task.isCancelled, self.anchor == anchor, !composition.isActive, preferences.showPredictions else { return }
        presentPredictions(words, at: client.caretRect, anchor: anchor)
    }

    private var candidateLimit: Int { preferences.automaticSizing ? 9 : preferences.pageSize }

    private func presentPredictions(_ original: [String], at rect: NSRect, anchor: ContextAnchor, editing: Bool = false) {
        guard self.anchor == anchor, panel.revision == anchor.revision else { return }
        guard let screen = Self.caretScreen(rect), let level, learningRevision == runtime.learningRevision else {
            if editing { clearContext() }
            return
        }
        let limit = candidateLimit
        let policy = engine.candidatePreferences
        predictionWords = policy.hasBlockedWords ? original.filter { !policy.isBlocked($0) } : original
        let previous = editing ? panel.predictions(for: self)?.selection : nil
        var words = predictionWords
        if let demoted = policy.demotions(input: nil, after: pinyin.context) {
            let layout = CandidateLayout(predictions: words, available: screen.visibleFrame.width - 10, limit: limit)
            let visible = layout.rows.first?.cells.count ?? 0
            CandidatePriority.lower(&words, in: 0..<visible, demoted: demoted) { $0 }
        }
        if words.isEmpty {
            panel.dismiss(for: self)
            self.anchor = ContextAnchor(offset: anchor.offset, revision: panel.revision)
            usage.resetContext()
            return
        }
        panel.showPredictions(for: self, words: words, at: rect, on: screen, clientLevel: level, limit: limit) { [weak self] key in
            guard let self, self.anchor != nil, !self.composition.isActive else { return }
            self.send(key)
        }
        if self.anchor == anchor {
            if editing, panel.revision == anchor.revision { clearContext(); return }
            if let strip = panel.predictions(for: self) {
                if let previous { panel.highlightPrediction(for: self, at: min(previous, strip.cells.count - 1)) }
                usage.shown(strip.cells, editing: editing)
            }
            self.anchor = ContextAnchor(offset: anchor.offset, revision: panel.revision)
        }
    }

    // The passive row only accepts clicks, Tab and Esc. Returning false
    // resumes the normal punctuation, spelling and editor key paths.
    private func handlePrediction(_ key: InputKey) -> Bool {
        if case .character(let c) = key, c.isASCII && c.isLowercase {
            guard isAtAnchor else { clearContext(); return false }
            predictionTask?.cancel()
            predictionTask = nil
            if panel.predictions(for: self) != nil { usage.resumedTyping() }
            predictionWords = []
            if preferences.learningEnabled || runtime.predictor != nil || usage.comparing { composingAfter = anchor }
            anchor = nil
            forecastForTyping()
            // The next spelling replaces the current row in the same panel.
            return false
        }
        guard preferences.showPredictions, let strip = panel.predictions(for: self),
              let action = PredictionAction.resolve(key, selection: strip.selection, count: strip.cells.count),
              isAtAnchor else {
            clearContext()
            return false
        }
        switch action {
        case .dismiss:
            usage.record(.predictionDismissed)
            clearContext()
            return true
        case .highlight(let index):
            panel.highlightPrediction(for: self, at: index)
            return true
        case .commit(let index):
            let text = strip.cells[index].text
            guard !engine.candidatePreferences.isBlocked(text) else { clearContext(); return true }
            if index > 0, preferences.learningEnabled, preferences.enhancedLearning,
               let first = strip.cells.first?.text, first != text, !Self.isSensitive(pinyin.context + first) {
                pendingSelection = (nil, text, first)
            }
            if usage.active, Self.isSensitive(pinyin.context + text) { usage.suppress() }
            return apply(.commit(text), confirmed: true, feedback: usage.prediction(index, key: key))
        }
    }

    private static func caretScreen(_ rect: NSRect) -> NSScreen? {
        guard rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.width.isFinite, rect.height.isFinite, rect != .zero else { return nil }
        return NSScreen.screens.first { $0.frame.contains(rect.origin) }
    }

    private func apply(_ result: InputResult, forced: Bool = false, confirmation: Int? = nil,
                       inlineEdit: Bool = false, confirmed: Bool = false,
                       feedback: SessionDiagnostics.Confirmation? = nil) -> Bool {
        guard let client else { hide(); return false }
        switch result {
        case .pass:
            if !composition.isActive { clearContext() }
            return false
        case .clear, .commit:
            let offset = confirmed ? confirmedOffset(in: client, verifying: feedback?.needsVerification == true) : nil
            let exit: StripExit
            if forced || lastMarked.isEmpty {
                exit = .immediate
            } else {
                let change = cadence.record(at: CACurrentMediaTime())
                exit = change.exit(for: result == .clear ? .cancel : .commit, inlineEdit: inlineEdit)
            }
            lastMarked = ""
            lastMarkedCaret = 0
            lastCaret = nil
            composition = pinyin
            if case .commit(let text) = result {
                var revision: UInt64 = 0
                panel.dismiss(for: self, effect: exit, confirmation: confirmation) { token in
                    revision = token
                    client.insert(text)
                }
                if confirmed, panel.revision == revision { remember(text, in: client, after: offset) }
                else { clearContext() }
                if let feedback, !client.secureInput {
                    let verified = offset.map { start in
                        anchor.map { $0.offset - text.utf16.count == start && $0.revision == revision } ?? false
                    } ?? false
                    usage.inserted(feedback, text: text, verified: verified)
                } else {
                    usage.resetContext()
                }
            } else {
                panel.dismiss(for: self, effect: exit, confirmation: confirmation)
                clearContext()
                client.mark(NSAttributedString(string: ""), caret: 0)
            }
        case .refresh:
            let display = composition.display
            let marked = !composition.isWordCompletion && !composition.isLiteral && display.utf8.contains(UInt8(ascii: "v"))
                && (composition.category == .emoji || composition.candidates.first?.isSupplementary != true)
                && engine.language == "zh-Hans"
                ? display.replacingOccurrences(of: "lv", with: "lü").replacingOccurrences(of: "nv", with: "nü") : display
            let caret = composition.markedCaret
            let textChanged = lastMarked != marked
            if textChanged || lastMarkedCaret != caret {
                lastMarked = marked
                lastMarkedCaret = caret
                let text = NSAttributedString(string: marked, attributes: Self.markedAttributes)
                client.mark(text, caret: caret)
            }
            // A selection-only change leaves the candidate window anchored
            // at the start of the marked text and does not count as typing.
            var screen: NSScreen?
            var resolveCaret: (() -> NSRect?)?
            if textChanged && !composition.expanded && composition.candidates.isEmpty { lastCaret = nil }
            if textChanged || (composition.expanded && lastCaret == nil) {
                if composition.expanded || !composition.candidates.isEmpty {
                    // A single screen fixes the available width before IMK
                    // reports the caret. Coalesce this client round trip with
                    // presentation. On multiple displays the width itself
                    // depends on the caret, so resolve it before hit testing.
                    let displays = NSScreen.screens
                    if deferPresentation, displays.count == 1, let display = displays.first {
                        screen = display
                        resolveCaret = { [weak self] in
                            guard let self, let client = self.client else { return nil }
                            let revision = self.panel.revision
                            let rect = client.caretRect
                            guard self.panel.revision == revision, Self.caretScreen(rect) != nil else { return nil }
                            self.lastCaret = rect
                            return rect
                        }
                    } else {
                        let rect = client.caretRect
                        screen = Self.caretScreen(rect)
                        if screen != nil { lastCaret = rect }
                    }
                }
                if level == nil { level = client.clientLevel }
            }
            let change: StripUpdate = textChanged ? cadence.record(at: CACurrentMediaTime()) : .interaction
            if composition === pinyin, rankedRevision != pinyin.revision, !isolatedSpelling, !sensitiveSequence,
               pinyin.allowsCandidateEdits {
                let demoted = engine.candidatePreferences.demotions(input: pinyin.raw, after: pinyin.context)
                pinyin.applyDemotions(demoted) { words in
                    CandidateLayout.compactRow(words, available: (screen?.visibleFrame.width ?? .infinity) - 10,
                                               limit: candidateLimit).cells.count
                }
                rankedRevision = pinyin.revision
            }
            panel.show(for: self, session: composition,
                       at: lastCaret ?? NSRect(origin: NSEvent.mouseLocation, size: .zero),
                       on: screen, clientLevel: level ?? 0, limit: candidateLimit,
                       catalog: engine.catalog, deferPresentation: deferPresentation,
                       change: change, resolveCaret: resolveCaret) { [weak self] key in
                self?.send(key)
            }
            if let previous = composingAfter {
                composingAfter = ContextAnchor(offset: previous.offset, revision: panel.revision)
            }
        }
        return true
    }
}

extension InputSession: CandidateMenuSource {
    // Popup menus run their own event loop. Check the live IMK range and
    // exact candidate again when the user chooses a command.
    private func canEditCandidate(at index: Int, text: String, revision: UInt64) -> Bool {
        guard let client, composition === pinyin, !sensitiveSequence, !isolatedSpelling, preferences.canEditCandidates,
              engine.candidatePreferences.available, !text.isEmpty,
              text.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }),
              !Self.isSensitive(pinyin.context + text), !client.secureInput,
              confirmedOffset(in: client, verifying: true) != nil,
              panel.revision == revision, learningRevision == runtime.learningRevision else { return false }
        if pinyin.isActive {
            guard pinyin.allowsCandidateEdits, pinyin.candidates.indices.contains(index) else { return false }
            let word = pinyin.candidates[index]
            return word.text == text && word.consumed == pinyin.raw.utf8.count
        }
        guard let anchor, anchor.revision == revision, preferences.showPredictions,
              let strip = panel.predictions(for: self), strip.cells.indices.contains(index) else { return false }
        return strip.cells[index].text == text
    }

    func candidateMenu(at index: Int, text: String) -> CandidateMenu? {
        let revision = panel.revision
        guard canEditCandidate(at: index, text: text, revision: revision) else { return nil }
        let code = pinyin.isActive ? pinyin.raw : nil
        let lowered = engine.candidatePreferences.demotions(input: code, after: pinyin.context)?(text) == true
        return CandidateMenu(isDemoted: lowered) { [weak self] operation in
            guard let self, canEditCandidate(at: index, text: text, revision: revision) else { return }
            do {
                if operation == .forget {
                    try runtime.deleteCandidate(text)
                    learningRevision = runtime.learningRevision
                    reverseLearning = nil
                    resetForecast()
                    if pinyin.isActive { _ = pinyin.refresh() }
                } else {
                    try engine.candidatePreferences.setDemoted(operation == .demote, text: text,
                                                               input: code, after: pinyin.context)
                }
            } catch {
                preferences.reportLearningError("无法保存候选词更改，请检查数据目录的写入权限。")
                return
            }
            if pinyin.isActive {
                rankedRevision = nil
                _ = apply(.refresh)
            } else if let anchor, let client {
                presentPredictions(predictionWords, at: client.caretRect, anchor: anchor, editing: true)
            }
        }
    }
}

enum PredictionAction: Equatable {
    case highlight(Int), commit(Int), dismiss

    // Only visible cells are addressable. A nil selection means the user
    // has not explicitly entered the row using the plain Tab key.
    static func resolve(_ key: InputKey, selection: Int?, count: Int) -> Self? {
        guard count > 0 else { return nil }
        let indices = 0..<count
        if let selection, !indices.contains(selection) { return nil }
        switch key {
        case .cancel: return .dismiss
        case .cycleTone: return .highlight(((selection ?? -1) + 1) % count)
        case .select(let index): return indices.contains(index) ? .commit(index) : nil
        default: break
        }
        guard let selection else { return nil }
        switch key {
        case .move(let delta):
            return .highlight(max(0, min(count - 1, selection + delta)))
        case .space, .enter:
            return .commit(selection)
        case .character(let c) where c.isASCII && c.isNumber:
            let index = (c.wholeNumberValue ?? 0) - 1
            return indices.contains(index) ? .commit(index) : nil
        default: return nil
        }
    }
}

private extension InputKey {
    var confirmsCandidate: Bool {
        switch self {
        case .space, .enter, .select: true
        case .character(let c): c.isASCII && c.isNumber
        default: false
        }
    }

    // Include punctuation that commits the default candidate. Number keys
    // and explicit selections keep the feedback for the chosen slot.
    var isTypingKey: Bool {
        switch self {
        case .space, .backspace: true
        case .character(let c): !c.isNumber
        default: false
        }
    }
}
