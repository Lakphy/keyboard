import AppKit
import KeyboardPinyin
import Testing
@testable import keyboard

/// IMK creates its own remote client proxy. Exercise the app's key translation,
/// native text client and candidate panel without switching the user's keyboard.
@MainActor struct InputSessionTests {
    @Test func keyDownToNativeEditor() async throws {
        _ = NSApplication.shared
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Lexicon.build(tsv: "ni\t你\t450\nhao\t好\t220\nni hao\t你好\t500", to: file)
        Runtime.shared = try Runtime(lexicon: Lexicon(url: file), testMode: true)
        defer { Runtime.shared = nil }
        let panel = Runtime.shared.panel
        panel.alphaValue = 0.001
        panel.ignoresMouseEvents = true
        let trial = Preview()
        let editor = trial.editor
        trial.window.contentView?.layoutSubtreeIfNeeded()
        trial.window.makeFirstResponder(editor)
        func key(_ characters: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws -> Bool {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: 0, windowNumber: 0, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            return editor.session.handle(event)
        }
        #expect(try !key("c", 8, .command))
        for (s, code) in zip(["n", "i", "h", "a", "o"], [45, 34, 4, 0, 31] as [UInt16]) {
            #expect(try key(s, code))
        }
        try await Task.sleep(for: .milliseconds(35))
        #expect(editor.string == "ni hao")
        #expect(editor.selectedRange() == NSRange(location: 6, length: 0))
        #expect(panel.isVisible)
        #expect(try key(" ", 49))
        try await Task.sleep(for: .milliseconds(35))
        #expect(editor.string == "你好")
        #expect(!panel.isVisible)
        #expect(try key("n", 45))
        editor.session.commitRaw()
        #expect(editor.string == "你好n")
        editor.string = ""
        editor.sample("nihao")
        #expect(try key("8", 28))
        #expect(editor.string == "ni hao 8")
        #expect(try key(" ", 49))
        #expect(editor.string == "你好8")
        editor.string = ""
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        Runtime.shared.engine.catalog = try CharacterCatalog(url: base.appending(path: "Data/characters.tsv"))
        editor.sample("nihao")
        #expect(try key("", 125))
        #expect(try key("", 48, .shift))
        #expect(editor.session.composition.category == .structure)
        #expect(editor.session.composition.candidates.isEmpty)
        #expect(panel.isVisible)
        #expect(panel.frame.size == CGSize(width: 397, height: 182))
        #expect(try key("", 48))
        #expect(editor.session.composition.category == .frequency)
        #expect(try key("", 126))
        #expect(!editor.session.composition.expanded)
        #expect(try key("", 53))
        #expect(!panel.isVisible)
    }
}

extension InputSessionTests {
    @Test func coalescedPanelDoesNotShowStaleTextOrDropImmediateSelections() async throws {
        _ = NSApplication.shared
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Lexicon.build(tsv: "ni\t你\t450\nhao\t好\t220\nni hao\t你好\t500", to: file)
        let runtime = try Runtime(lexicon: Lexicon(url: file), testMode: true)
        let panel = runtime.panel
        panel.alphaValue = 0.001
        panel.ignoresMouseEvents = true
        let editor = TrialEditor(frame: NSRect(x: 0, y: 0, width: 580, height: 90))
        let session = InputSession(client: editor, runtime: runtime, deferPresentation: true)
        func type() {
            for c in "nihao" { _ = session.send(.character(c)) }
        }
        type()
        #expect(!panel.isVisible)
        #expect(session.composition.visibleDigitCount > 0)
        _ = session.send(.character("1"))
        #expect(editor.string == "你好")
        try await Task.sleep(for: .milliseconds(45))
        #expect(!panel.isVisible)
        editor.string = ""
        type()
        _ = session.send(.toggleExpansion)
        _ = session.send(.cancel)
        type()
        try await Task.sleep(for: .milliseconds(45))
        #expect(panel.isVisible && panel.frame.height == 28)
        _ = session.send(.toggleExpansion)
        _ = session.send(.move(1))
        try await Task.sleep(for: .milliseconds(45))
        #expect(panel.frame.height == 182)
        _ = session.send(.space)
        #expect(editor.string == "👋")
        #expect(!panel.isVisible)
    }
}

extension InputSessionTests {
    @Test func realKeyCodesAndMarkedCaretFollowTheActiveEditingState() throws {
        _ = NSApplication.shared
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Lexicon.build(tsv: "ni\t你\t450\nhao\t好\t220\nni hao\t你好\t500\nmu\t木\t300\nmu mu\t木木\t400", to: file)
        let runtime = try Runtime(lexicon: Lexicon(url: file), testMode: true)
        runtime.panel.alphaValue = 0.001
        runtime.panel.ignoresMouseEvents = true
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        runtime.engine.catalog = try CharacterCatalog(url: root.appending(path: "Data/characters.tsv"))
        let editor = TrialEditor(frame: NSRect(x: 0, y: 0, width: 600, height: 120))
        let session = InputSession(client: editor, runtime: runtime)
        defer { session.hide() }
        func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws -> Bool {
            let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: code))
            return session.handle(key)
        }
        func type(_ spelling: String) {
            editor.string = ""
            for letter in spelling { _ = session.send(.character(letter)) }
        }

        for code: UInt16 in [36, 76, 49, 53, 51] { #expect(try !press(code)) }
        for code: UInt16 in [36, 76] {
            type("nihao")
            #expect(try press(124))
            #expect(try press(code))
            #expect(editor.string == "👋" && !editor.hasMarkedText())
            #expect(try !press(code))
        }
        type("nihao")
        #expect(try press(123))
        #expect(editor.string == "ni hao")
        #expect(editor.selectedRange().location == 2)
        #expect(try press(49))
        #expect(editor.string == "你hao" && editor.selectedRange().location == 1)
        #expect(try press(51))
        #expect(editor.string == "你ha" && editor.selectedRange().location == 3)
        #expect(try press(36))
        #expect(editor.string == "你ha" && !editor.hasMarkedText())

        type("nihao")
        #expect(try press(125))
        #expect(try press(48, .shift))
        #expect(session.composition.candidates.isEmpty)
        #expect(try press(49))
        #expect(editor.string == "你好")
        type("mumu")
        #expect(try press(49, .shift))
        #expect(session.composition.category == .structure && session.composition.expanded)
        #expect(try press(49))
        #expect(editor.string == "林")
        type("mumu")
        #expect(try press(49, .shift))
        #expect(try press(36))
        #expect(editor.string == "mumu")
    }
}

extension InputSessionTests {
    @Test func trialEditorRetainsMarkedTextAndFocusDuringCandidateEdits() throws {
        _ = NSApplication.shared
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Lexicon.build(tsv: "tian\t天\t900\ntian\t田\t800\ntian\t填\t700", to: file)
        let runtime = try Runtime(lexicon: Lexicon(url: file), testMode: true, preview: true)
        Runtime.shared = runtime
        let trial = Preview()
        let editor = trial.editor
        let panel = runtime.panel
        defer { editor.session.hide(); Runtime.shared = nil }
        panel.alphaValue = 0.001
        panel.ignoresMouseEvents = true
        trial.window.contentView?.layoutSubtreeIfNeeded()
        editor.sample("tian")
        let marked = editor.markedRange()
        let position = editor.selectedRange()
        let left = CGPoint(x: 15, y: 14)
        let menu = try #require(panel.candidateMenu(at: left))
        menu.performActionForItem(at: try #require(menu.items.firstIndex { $0.title == "降低优先级" }))
        #expect(editor.session.composition.candidates.prefix(3).map(\.text) == ["田", "填", "天"])
        #expect(editor.string == "tian" && editor.hasMarkedText())
        #expect(editor.selectedRange() == position && editor.markedRange() == marked)
        #expect(trial.window.firstResponder === editor)
        let second = try #require(panel.candidateMenu(at: left))
        let confirmation = try #require(second.items.first { $0.title == "彻底删除此词" }?.submenu)
        #expect(confirmation.items.first?.title == "确认删除「田」")
        confirmation.performActionForItem(at: 0)
        #expect(editor.string == "tian" && editor.hasMarkedText() && trial.window.firstResponder === editor)
        #expect(editor.session.composition.candidates.prefix(2).map(\.text) == ["填", "天"])
        editor.session.send(.space)
        #expect(editor.string == "填" && !editor.hasMarkedText())
    }
}
