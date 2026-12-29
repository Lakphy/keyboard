import AppKit
import KeyboardCore
import KeyboardPinyin
import Testing
@testable import keyboard

@MainActor struct EnglishSessionTests {
    private final class Fixture {
        let runtime: Runtime
        let editor: TrialEditor
        let session: InputSession

        @MainActor init() throws {
            _ = NSApplication.shared
            let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            try Lexicon.build(tsv: "ni\t你\t450\nhao\t好\t220\nni hao\t你好\t500", to: url)
            let vocabulary = URL(filePath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Data/english.txt")
            runtime = try Runtime(lexicon: Lexicon(url: url), testMode: true, englishVocabulary: vocabulary)
            runtime.panel.alphaValue = 0.001
            runtime.panel.ignoresMouseEvents = true
            editor = TrialEditor(frame: NSRect(x: 0, y: 0, width: 600, height: 90))
            session = InputSession(client: editor, runtime: runtime)
        }

        @MainActor func key(_ text: String, _ code: UInt16 = 0, _ flags: NSEvent.ModifierFlags = []) throws -> Bool {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, characters: text,
                charactersIgnoringModifiers: text.lowercased(), isARepeat: false, keyCode: code))
            return session.handle(event)
        }

        @MainActor func type(_ text: String) throws {
            for c in text {
                #expect(try key(String(c), 0, c.isUppercase ? .shift : []))
            }
        }
    }

    @Test func lowercaseEnglishAndPinyinShareOneSession() throws {
        let f = try Fixture()
        defer { f.session.hide() }
        try f.type("love")
        #expect(f.editor.string == "love")
        #expect(!f.session.composition.isWordCompletion)
        #expect(try f.key(" ", 49))
        try f.type("hel")
        #expect(f.editor.string == "lovehel")
        #expect(try f.key("\r", 36))
        try f.type("wor")
        #expect(try f.key(" ", 49))
        try f.type("nihao")
        #expect(try f.key(" ", 49))
        #expect(f.editor.string == "lovehelworld你好")
        #expect(!f.editor.hasMarkedText() && !f.runtime.panel.isVisible)
    }

    @Test func caseSwitchRespectsTheCaretAndAnExplicitReturnToTheFirstSlot() throws {
        let f = try Fixture()
        defer { f.session.hide() }
        try f.type("i")
        #expect(try f.key("", 123))
        try f.type("P")
        #expect(f.session.composition.raw == "P")
        #expect(try f.key("", 53))
        #expect(f.editor.string == "i")
        try f.type("Hel")
        #expect(try f.key("", 124))
        #expect(try f.key("", 123))
        #expect(try f.key("\t", 48))
        #expect(f.editor.string == "iHel")
    }

    @Test func shiftStartsOneWordAndSpaceReturnsToPinyin() throws {
        let f = try Fixture()
        defer { f.session.hide() }
        #expect(try f.key("H", 4, .shift))
        #expect(f.editor.hasMarkedText() && f.runtime.panel.isVisible)
        try f.type("el")
        #expect(f.editor.string == "Hel")
        #expect(f.session.composition.candidates.prefix(3).map(\.text) == ["Hel", "Hello", "Help"])
        #expect(try f.key("", 124))
        #expect(try f.key(" ", 49))
        #expect(f.editor.string == "Hello" && !f.editor.hasMarkedText())
        try f.type("nihao")
        #expect(!f.session.composition.isWordCompletion)
        #expect(try f.key(" ", 49))
        #expect(f.editor.string == "Hello你好")
    }

    @Test func heldShiftSupportsNumberKeysAndTabCompletesWithoutToneCycling() throws {
        let f = try Fixture()
        defer { f.session.hide() }
        try f.type("HEL")
        #expect(f.session.composition.candidates.prefix(3).map(\.text) == ["HEL", "HELLO", "HELP"])
        #expect(try f.key("2", 19))
        #expect(f.editor.string == "HELLO")
        try f.type("Dev")
        #expect(f.editor.string == "HELLODev")
        #expect(try f.key("\t", 48))
        #expect(f.editor.string == "HELLODeveloper")
        try f.type("SwiftUI")
        #expect(try f.key("\r", 36))
        #expect(f.editor.string == "HELLODeveloperSwiftUI")
    }

    @Test func midWordTransitionOnlyJoinsRecognizedMixedCaseNames() throws {
        let f = try Fixture()
        defer { f.session.hide() }
        for (prefix, expected) in [("iP", "iPhone"), ("macO", "macOS")] {
            f.editor.string = ""
            try f.type(prefix)
            #expect(f.session.composition.raw == prefix)
            #expect(f.session.composition.candidates.dropFirst().first?.text == expected)
            #expect(try f.key("\t", 48))
            #expect(f.editor.string == expected)
        }
        f.editor.string = ""
        try f.type("nihaoHel")
        #expect(f.session.composition.raw == "Hel")
        #expect(try f.key("", 53))
        #expect(f.editor.string == "nihao")
    }

    @Test func englishPunctuationDeletionAndFocusLossPreserveSpelling() throws {
        let f = try Fixture()
        defer { f.session.hide() }
        try f.type("IPv6")
        #expect(f.editor.string == "IPv6")
        #expect(try f.key(".", 47))
        #expect(f.editor.string == "IPv6.")
        try f.type("Git")
        #expect(try f.key("", 124))
        f.session.commitRaw()
        #expect(f.editor.string == "IPv6.Git")
        #expect(try f.key("h", 4, .shift))
        #expect(f.editor.string == "IPv6.GitH")
        #expect(try f.key("", 51, .shift))
        #expect(!f.editor.hasMarkedText() && !f.runtime.panel.isVisible)
        #expect(!f.session.composition.isWordCompletion)
        #expect(try !f.key("H", 4, [.command, .shift]))
        #expect(try !f.key("H", 4, [.control, .shift]))
        #expect(try !f.key("H", 4, .capsLock))
        #expect(!f.session.composition.isActive)
    }

    @Test func englishExpansionUsesRealWordSlotsWithoutChineseCategories() throws {
        let f = try Fixture()
        defer { f.session.hide() }
        try f.type("Hel")
        #expect(try f.key("", 125))
        let c = f.session.composition
        let grid = CandidateLayout(session: c, available: 900, limit: 9, catalog: nil)
        #expect(grid.expanded && !grid.showsCategories)
        #expect(grid.size.height == CGFloat(min(5, grid.rows.count)) * 28 + 8)
        let target = try #require(grid.rows.first?.cells.dropFirst().first)
        #expect(f.session.send(.select(target.id)))
        #expect(f.editor.string == target.text)
    }
}

extension EnglishSessionTests {
    @Test func toneCyclingKeepsEnglishAndStrokeShortcutsIntact() throws {
        let f = try Fixture()
        defer { f.session.hide() }
        let data = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Data")
        f.runtime.engine.catalog = try CharacterCatalog(url: data.appending(path: "characters.tsv"))
        f.runtime.engine.strokes = try StrokeIndex(url: data.appending(path: "strokes.tsv"))
        for word in ["apple", "video", "have", "us", "up", "user"] {
            f.editor.string = ""
            try f.type(word)
            #expect(try f.key("", 48))
            #expect(f.editor.string == word)
            #expect(try f.key("", 36))
            #expect(f.editor.string == word && !f.editor.hasMarkedText())
        }
        f.editor.string = ""
        try f.type("ux")
        #expect(f.editor.string == "画＊")
        #expect(f.session.composition.candidates.contains { $0.text == "UX" })
        #expect(try f.key(" ", 49))
        #expect(f.editor.string == "一")
    }
}
