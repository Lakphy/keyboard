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
    var followsDigit: Bool? { get }
}

// Swift's isNumber also includes characters such as 一, 两 and 十.
extension Character {
    var isDecimalDigit: Bool { unicodeScalars.count == 1 && unicodeScalars.first?.properties.numericType == .decimal }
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

    @discardableResult func send(_ key: InputKey) -> Bool {
        if composition.isLiteral {
            composition.usePunctuation = !composition.isWordCompletion && preferences.chinesePunctuation
            return apply(composition.handle(key))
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
        let result = composition.handle(key, precedingDigit: precedingDigit)
        if !composition.expanded && composition.selection >= composition.pageSize
            && composition.candidates.indices.contains(composition.selection) {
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
        interruptedNumber = false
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
            let marked = !composition.isWordCompletion && !composition.isLiteral && display.utf8.contains(UInt8(ascii: "v"))
                && composition.candidates.first?.isSupplementary != true && engine.language == "zh-Hans"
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
