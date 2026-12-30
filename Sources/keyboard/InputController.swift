import AppKit
import Carbon.HIToolbox
import InputMethodKit
import KeyboardPinyin

/// IMK delivers controller callbacks on the application's main run loop.
/// Keep the legacy Objective-C protocol boundary separate from the UI model.
@objc(KeyboardInputController)
final class KeyboardInputController: IMKInputController, TextClient {
    @MainActor private var session: InputSession?
    @MainActor private func activateIfNeeded() -> InputSession {
        if let session { return session }
        let active = InputSession(client: self, runtime: Runtime.shared, deferPresentation: true)
        session = active
        return active
    }

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event else { return false }
        nonisolated(unsafe) let keyDown = event
        return MainActor.assumeIsolated { activateIfNeeded().handle(keyDown) }
    }

    override func commitComposition(_ sender: Any!) {
        MainActor.assumeIsolated { session?.commitRaw() }
    }

    override func deactivateServer(_ sender: Any!) {
        MainActor.assumeIsolated {
            session?.commitRaw()
            session?.hide()
            // IMK may briefly deactivate the same client after a commit.
            // Preserve its quote pairing until inputControllerWillClose.
        }
        super.deactivateServer(sender)
    }

    override func inputControllerWillClose() {
        MainActor.assumeIsolated {
            session?.hide()
            session = nil
        }
        super.inputControllerWillClose()
    }

    override func hidePalettes() {
        MainActor.assumeIsolated { session?.hide() }
    }

    override func menu() -> NSMenu! {
        nonisolated(unsafe) var result: NSMenu?
        MainActor.assumeIsolated {
            let menu = NSMenu()
            let punctuation = menu.addItem(withTitle: "使用半角标点符号", action: #selector(togglePunctuation(_:)), keyEquivalent: "h")
            punctuation.keyEquivalentModifierMask = [.option, .shift]
            punctuation.state = Runtime.shared.preferences.chinesePunctuation ? .off : .on
            menu.addItem(.separator())
            menu.addItem(withTitle: "keyboard 设置…", action: #selector(openSettings(_:)), keyEquivalent: "")
            result = menu
        }
        return result
    }

    @objc private func togglePunctuation(_ sender: Any?) {
        MainActor.assumeIsolated { Runtime.shared.preferences.chinesePunctuation.toggle() }
    }

    @objc private func openSettings(_ sender: Any?) {
        MainActor.assumeIsolated { Runtime.shared.showSettings() }
    }

    @MainActor func mark(_ text: NSAttributedString, caret: Int) {
        let range = NSRange(location: min(max(0, caret), text.length), length: 0)
        client()?.setMarkedText(text, selectionRange: range, replacementRange: insertion)
    }

    @MainActor func insert(_ text: String) {
        client()?.insertText(text, replacementRange: insertion)
    }

    @MainActor var selection: NSRange { client()?.selectedRange() ?? insertion }
    @MainActor var markedSelection: NSRange { client()?.markedRange() ?? insertion }
    @MainActor var secureInput: Bool { IsSecureEventInputEnabled() }
    @MainActor var inputScenario: InputScenario {
        InputScenario.classify(client()?.bundleIdentifier())
    }
    @MainActor var clientLevel: Int { Int(client()?.windowLevel() ?? 0) }
    @MainActor var followsDigit: Bool? {
        guard let input = client() else { return nil }
        let offset = input.selectedRange().location
        guard offset != NSNotFound else { return nil }
        guard offset > 0 else { return false }
        let range = NSRange(location: offset - 1, length: 1)
        return input.attributedSubstring(from: range)?.string.last?.isDecimalDigit
    }

    @MainActor var caretRect: NSRect {
        guard let client = client() else { return .zero }
        var rect = NSRect.zero
        _ = client.attributes(forCharacterIndex: 0, lineHeightRectangle: &rect)
        if rect == .zero {
            let marked = client.markedRange()
            let range = marked.location == NSNotFound ? client.selectedRange() : marked
            if range.location != NSNotFound {
                rect = client.firstRect(forCharacterRange: NSRange(location: range.location, length: 0),
                                        actualRange: nil)
            }
        }
        return rect
    }
}
