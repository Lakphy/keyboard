import AppKit
import KeyboardPinyin
import Testing
@testable import keyboard

@MainActor struct SymbolSessionTests {
    let runtime: Runtime
    let editor: TrialEditor
    let session: InputSession

    init() throws {
        _ = NSApplication.shared
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Lexicon.build(tsv: """
            ni hao\t你好\t900
            ni\t你\t800
            hao\t好\t700
            lv\t绿\t500
            nv\t女\t500
            qu\t去\t500
            xu\t需\t500
            xue xi\t学习\t800
            """, to: file)
        runtime = try Runtime(lexicon: Lexicon(url: file), testMode: true)
        runtime.panel.alphaValue = 0.001
        runtime.panel.ignoresMouseEvents = true
        editor = TrialEditor(frame: NSRect(x: 0, y: 0, width: 620, height: 90))
        session = InputSession(client: editor, runtime: runtime)
    }

    private func press(_ text: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = [],
                       base: String? = nil, repeated: Bool = false) throws -> Bool {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: 0, windowNumber: 0, context: nil, characters: text,
            charactersIgnoringModifiers: base ?? text, isARepeat: repeated, keyCode: code))
        return session.handle(event)
    }

    @Test func shiftOptionAndHalfWidthShortcut() throws {
        defer { session.hide() }
        #expect(try press("{", 33, .shift))
        #expect(try press("|", 42, .shift))
        #expect(try press("}", 30, .shift))
        #expect(try press("…", 41, .option, base: ";"))
        #expect(editor.string == "「｜」……")
        for c in "nihao" { session.send(.character(c)) }
        #expect(try press("≤", 43, .option, base: ","))
        #expect(editor.string == "「｜」……你好≤")
        #expect(try press("Ó", 4, [.option, .shift], base: "H"))
        #expect(!runtime.preferences.chinesePunctuation)
        #expect(try press("Ó", 4, [.option, .shift], base: "H", repeated: true))
        #expect(try !press("{", 33, .shift))
        #expect(try !press("…", 41, .option, base: ";"))
        #expect(try !press("Ó", 4, [.option, .shift, .command], base: "H"))
        #expect(try press("Ó", 4, [.option, .shift], base: "H"))
        #expect(runtime.preferences.chinesePunctuation)
    }

    @Test func quotesRemainPairedAcrossCommitsAndPaletteHiding() throws {
        defer { session.hide() }
        #expect(try press("\"", 39, .shift))
        #expect(try press("'", 39))
        for c in "nihao" { session.send(.character(c)) }
        #expect(try press(" ", 49))
        session.commitRaw()
        session.hide()
        #expect(try press("'", 39))
        #expect(try press("\"", 39, .shift))
        #expect(editor.string == "“‘你好’”")
        #expect(try press("“", 33, .option, base: "["))
        #expect(try press("“", 33, .option, base: "["))
        #expect(editor.string == "“‘你好’”“”")
    }

    @Test func numbersDependOnSurroundingTextAndKeyboardSection() throws {
        defer { session.hide() }
        editor.string = "你好12"
        editor.setSelectedRange(NSRange(location: 4, length: 0))
        #expect(try !press(":", 41, .shift))
        #expect(try !press(".", 47))
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        #expect(try press(":", 41, .shift))
        #expect(try !press(".", 65, .numericPad))
        #expect(try press(".", 47))
        #expect(editor.string == "你好：。12")
    }

    @Test func markedVAndLiteralContinuations() throws {
        defer { session.hide() }
        for (input, marked) in [("xvexi", "xve xi"), ("qv", "qv"), ("lv", "lü"), ("nv", "nü"), ("v", "v")] {
            editor.string = ""
            for c in input { session.send(.character(c)) }
            #expect(editor.string == marked)
            #expect(try press("\r", 36))
            #expect(editor.string == input)
        }
        editor.string = ""
        for c in "lv" { session.send(.character(c)) }
        #expect(try press("@", 19, .shift))
        #expect(!runtime.panel.isVisible && editor.hasMarkedText())
        for c in "Mail2.com" { session.send(.character(c)) }
        #expect(try press(" ", 49))
        #expect(editor.string == "lv@Mail2.com")
        #expect(!editor.hasMarkedText())
        editor.string = ""
        for c in "nihao." { session.send(.character(c)) }
        #expect(editor.string == "ni hao 。" && editor.hasMarkedText())
        #expect(try press(" ", 49))
        #expect(editor.string == "你好。")
    }
}

extension SymbolSessionTests {
    @Test func convertedGlyphsMustNotReplaceAnExistingMarkedRange() throws {
        defer { session.hide() }
        for c in "nihao" { session.send(.character(c)) }
        #expect(try press("。", 47))
        #expect(editor.string == "ni hao 。")
        #expect(try press(" ", 49))
        #expect(editor.string == "你好。")
        for c in "nihao@a" { session.send(.character(c)) }
        #expect(try press("！", 18, .shift))
        #expect(editor.string == "你好。nihao@a！")
        editor.string = "2"
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        #expect(try press("。", 47))
        #expect(editor.string == "2.")
        #expect(try !press("。", 47, .command))
    }

    @Test func navigationNeverReplacesMarkedTextWithControlCharacters() throws {
        defer { session.hide() }
        for key: UInt16 in [115, 116, 117, 119, 121, 123, 124] {
            #expect(try !press("", key))
        }
        for (code, modifiers) in [(UInt16(123), NSEvent.ModifierFlags.option), (123, []), (123, .shift)] {
            editor.string = ""
            for c in "nihao" { session.send(.character(c)) }
            #expect(try press("\u{1c}", code, modifiers))
            #expect(editor.selectedRange().location == 2)
            #expect(try press("", 51, .shift))
            #expect(editor.selectedRange().location == 2)
            #expect(try press("\u{7f}", 117))
            #expect(session.composition.raw == "niao" && editor.selectedRange().location == 2)
            #expect(try press("\r", 36))
            #expect(editor.string == "niao" && !editor.hasMarkedText())
        }
        for code: UInt16 in [116, 121] {
            editor.string = ""
            for c in "nihao" { session.send(.character(c)) }
            #expect(try press("", code))
            #expect(!session.composition.expanded && !session.composition.navigating)
            #expect(try press("\r", 36))
            #expect(editor.string == "nihao")
        }
        editor.string = ""
        for c in "nihao" { session.send(.character(c)) }
        #expect(try press("\u{1}", 115))
        #expect(editor.selectedRange().location == 0)
        #expect(try press("\u{4}", 119))
        #expect(editor.selectedRange().location == 6)
        #expect(try press("\u{8}", 51, .option))
        #expect(editor.string == "ni" && editor.hasMarkedText())
        #expect(try press("\u{8}", 51, .option))
        #expect(editor.string.isEmpty && !editor.hasMarkedText())
    }

    @Test func chineseNumeralsAndInterruptedNumbersKeepChinesePunctuation() throws {
        defer { session.hide() }
        for word in ["第一", "周五", "十二", "壹", "Ⅱ", "½"] {
            editor.string = word
            editor.setSelectedRange(NSRange(location: word.utf16.count, length: 0))
            #expect(try press(".", 47))
            #expect(editor.string == word + "。")
        }
        editor.string = "2"
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        #expect(try !press(".", 47))
        #expect(try !press("", 123))
        #expect(try !press("", 124))
        #expect(try press(":", 41, .shift))
        #expect(editor.string == "2：")
    }

    @Test func unassignedZeroAndOptionNumberInsertAtTheCursor() throws {
        defer { session.hide() }
        for digit in ["2", "0"] {
            editor.string = ""
            for c in "nihao" { session.send(.character(c)) }
            #expect(try press("", 123))
            if digit == "2" {
                #expect(try press("™", 19, .option, base: "2"))
            } else {
                #expect(try press("0", 29))
            }
            #expect(editor.string == "ni \(digit) hao")
            #expect(editor.selectedRange().location == 4)
            #expect(try press("\r", 36))
            #expect(editor.string == "ni\(digit)hao")
        }
    }

    @Test func reverseOptionTabAndPlainV() throws {
        defer { session.hide() }
        let data = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Data")
        runtime.engine.catalog = try CharacterCatalog(url: data.appending(path: "characters.tsv"))
        for c in "ni" { session.send(.character(c)) }
        #expect(try press("", 48, [.option, .shift]))
        #expect(editor.string == "nì" && session.composition.tone == 4)
        #expect(try press("", 48, .option))
        #expect(editor.string == "ni" && session.composition.tone == 0)
        #expect(try press("", 53))
        #expect(session.send(.character("v")))
        #expect(try press("", 48))
        #expect(try press("\r", 36))
        #expect(editor.string == "v")
    }
}
