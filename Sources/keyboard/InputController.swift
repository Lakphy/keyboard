import AppKit
import InputMethodKit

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
            session = nil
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
            menu.addItem(withTitle: "keyboard 设置…", action: #selector(openSettings(_:)), keyEquivalent: "")
            result = menu
        }
        return result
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

    @MainActor var clientLevel: Int { Int(client()?.windowLevel() ?? 0) }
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
