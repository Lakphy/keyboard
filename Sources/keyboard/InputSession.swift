import AppKit
import KeyboardCore
import KeyboardPinyin
import KeyboardEnglish
import KeyboardPreferences

@MainActor protocol TextClient: AnyObject {
    func mark(_ text: NSAttributedString, caret: Int)
    func insert(_ text: String)
    var caretRect: NSRect { get }
    var clientLevel: Int { get }
}

let insertion = NSRange(location: NSNotFound, length: 0)

@MainActor final class InputSession {
    private(set) var composition: Composition
    private let pinyin: Composition
    private let english: Composition
    private let completions: EnglishEngine
    private let engine: PinyinEngine
    private let panel: CandidatePanel
    private let preferences: PreferenceStore
    weak var client: (any TextClient)?
    private var cadence = TypingCadence()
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

    init(client: any TextClient, runtime: Runtime, deferPresentation: Bool = false) {
        self.deferPresentation = deferPresentation
        self.client = client
        engine = runtime.engine
        pinyin = Composition(engine: runtime.engine, suggestions: runtime.english)
        completions = runtime.english
        english = Composition(engine: runtime.english)
        composition = pinyin
        panel = runtime.panel
        preferences = runtime.preferences
    }

    func handle(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let flags = event.modifierFlags
        guard flags.intersection([.command, .control]).isEmpty else { return false }
        if flags.contains(.option) {
            if event.keyCode == 48 { return composition.isWordCompletion ? false : send(.cycleTone) }
            if let raw = event.charactersIgnoringModifiers, raw.count == 1, let c = raw.first,
               c.isASCII && c.isNumber {
                return composition.isActive ? send(.literal(raw)) : apply(.commit(raw))
            }
            return false
        }
        if flags.contains(.capsLock) {
            commitRaw()
            return false
        }
        let key: InputKey
        switch event.keyCode {
        case 36, 76: key = .enter
        case 49: key = flags.contains(.shift) && !composition.isWordCompletion ? .structureShortcut : .space
        case 51: key = flags.contains(.shift) && !composition.isWordCompletion ? .endOfSpelling : .backspace
        case 53: key = .cancel
        case 123: key = .move(-1)
        case 124: key = .move(1)
        case 126: key = composition.expanded && composition.rowIndex == 0 ? .toggleExpansion : .page(-1)
        case 125: key = composition.expanded ? .page(1) : .toggleExpansion
        case 116: key = .page(-1)
        case 121: key = .page(1)
        case 48:
            if composition.isWordCompletion {
                if flags.contains(.shift) { return send(.move(-1)) }
                let chosen = !composition.navigating && composition.candidates.count > 1 ? 1 : composition.selection
                return send(.select(chosen))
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
            guard let text = event.characters, text.count == 1, let c = text.first,
                  let ascii = c.asciiValue, (33...126).contains(ascii) else { return false }
            key = .character(flags.contains(.shift) && c.isLowercase ? Character(c.uppercased()) : c)
        }
        return send(key)
    }

    @discardableResult func send(_ key: InputKey) -> Bool {
        // Shift starts one English word. Subsequent letters keep their own
        // case, including after Shift is released. Never flush a second
        // capital as a separate word.
        if case .character(let c) = key, c.isASCII, c.isUppercase, !composition.isWordCompletion {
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
        if composition.isActive && !composition.isWordCompletion && !composition.expanded {
            switch key {
            case .move(-1) where composition.selection == 0:
                return apply(composition.handle(.shortenSegment))
            case .character("="), .character("-"), .character("["), .character("]"), .page(1):
                return apply(composition.handle(.toggleExpansion))
            default: break
            }
        }
        // Snapshot before a commit resets the composition's navigation state.
        let editing = !composition.navigating && !composition.expanded
        let result = composition.handle(key)
        if !composition.expanded && composition.selection >= composition.pageSize {
            return apply(composition.handle(.toggleExpansion))
        }
        return apply(result, confirmation: confirmation, inlineEdit: editing && key.isTypingKey)
    }

    func commitRaw() {
        cadence = TypingCadence()
        _ = apply(composition.endComposition(), animated: false)
    }

    func hide() {
        cadence = TypingCadence()
        level = nil
        panel.dismiss(for: self)
    }

    private func apply(_ result: InputResult, animated: Bool = true, confirmation: Int? = nil,
                       inlineEdit: Bool = false) -> Bool {
        guard let client else { hide(); return false }
        switch result {
        case .pass: return false
        case .clear, .commit:
            let exit: StripExit
            if !animated || lastMarked.isEmpty {
                exit = .immediate
            } else {
                let change = cadence.record(at: CACurrentMediaTime())
                exit = change.exit(for: result == .clear ? .cancel : .commit, inlineEdit: inlineEdit)
            }
            lastMarked = ""
            lastMarkedCaret = 0
            lastCaret = nil
            composition = pinyin
            panel.dismiss(for: self, effect: exit, confirmation: confirmation)
            if case .commit(let text) = result {
                client.insert(text)
            } else {
                client.mark(NSAttributedString(string: ""), caret: 0)
            }
        case .refresh:
            let display = composition.display
            let marked = !composition.isWordCompletion && display.contains("v")
                && composition.candidates.first?.isSupplementary != true && engine.language == "zh-Hans"
                ? display.replacingOccurrences(of: "v", with: "ü") : display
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
            if textChanged {
                let rect = client.caretRect
                if rect.origin.x.isFinite && rect.origin.y.isFinite &&
                    rect.width.isFinite && rect.height.isFinite && rect != .zero &&
                    NSScreen.screens.contains(where: { $0.frame.contains(rect.origin) }) {
                    lastCaret = rect
                }
                if level == nil { level = client.clientLevel }
            }
            let change: StripUpdate = textChanged ? cadence.record(at: CACurrentMediaTime()) : .interaction
            panel.show(for: self, session: composition,
                       at: lastCaret ?? NSRect(origin: NSEvent.mouseLocation, size: .zero),
                       clientLevel: level ?? 0, limit: preferences.automaticSizing ? 9 : preferences.pageSize,
                       catalog: engine.catalog, deferPresentation: deferPresentation,
                       change: change) { [weak self] key in
                self?.send(key)
            }
        }
        return true
    }
}

private extension InputKey {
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
