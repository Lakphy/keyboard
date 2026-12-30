import AppKit
import KeyboardCore
import KeyboardPinyin
import Testing
@testable import keyboard

/// Exercise the actual layout, keyboard hit map and search state independently
/// of the supported Unicode version and the exact scores of the live index.
@MainActor struct EmojiBrowserTests {
    private final class BrowserEngine: CandidateRefining {
        let language = "zh-Hans"
        var query = ""
        var learned = false
        let glyphs = ["🧑🏽‍💻", "🇨🇳", "1️⃣", "🏳️‍🌈", "🫱🏻‍🫲🏿", "👩🏻‍❤️‍👨🏽"]

        func accepts(_ c: Character, after input: String) -> Bool { c.isLetter || c == "'" }
        func recordSelection(input: String, text: String) { learned = true }
        func annotation(for candidate: Candidate, category: CandidateCategory) -> String? { nil }
        func convert(_ input: String) -> Conversion {
            let marked = input == "nihao" ? "ni hao" : input
            let words = input.hasPrefix("z") ? [] : [Candidate("好", consumed: input.count)]
            return Conversion(markedText: marked, candidates: words)
        }
        func refine(_ conversion: Conversion, tone: Int, category: CandidateCategory) -> Conversion {
            guard category == .emoji else { return conversion }
            query = conversion.markedText
            let count = query.count
            let matches = (0..<4_100).map {
                Candidate(glyphs[($0 + count) % glyphs.count], consumed: count, isSupplementary: true)
            }
            return Conversion(markedText: query, candidates: matches)
        }
    }

    @Test func shortStripAndUnrecognizedInputBothOpenLiveEmojiSearch() throws {
        let engine = BrowserEngine()
        let c = Composition(engine: engine)
        _ = c.handle(.character("n"))
        let strip = CandidateLayout(session: c, available: 397, limit: 9, catalog: nil)
        #expect(!strip.more && strip.showsExpandButton)
        let cell = try #require(strip.rows.first?.cells.first)
        #expect(strip.size.width == cell.width + 28)
        #expect(c.handle(.cancel) == .clear)
        _ = c.handle(.character("z"))
        #expect(c.candidates.isEmpty)
        _ = c.handle(.toggleExpansion)
        _ = c.handle(.categorize(.emoji))
        #expect(c.candidates.first?.text == engine.glyphs[1])
        _ = c.handle(.highlight(3_000))
        _ = c.handle(.character("z"))
        #expect(c.category == .emoji && c.expanded && c.selection == 0)
        #expect(c.candidates.first?.text == engine.glyphs[2])
        _ = c.handle(.backspace)
        #expect(engine.query == "z" && c.category == .emoji)
        #expect(c.handle(.enter) == .commit("🇨🇳"))
        #expect(!c.isActive && !engine.learned && c.category == .frequency)
    }

    @Test func narrowedEmojiReplacesOnlyItsSegmentAndLeavesTheRestEditable() {
        let engine = BrowserEngine()
        let c = Composition(engine: engine)
        for ch in "nihao" { _ = c.handle(.character(ch)) }
        _ = c.handle(.shortenSegment)
        _ = c.handle(.categorize(.emoji))
        #expect(engine.query == "ni" && c.display == "ni hao" && c.markedCaret == 2)
        #expect(c.handle(.select(2)) == .refresh)
        #expect(c.category == .frequency && c.raw == "hao")
        #expect(c.display == "🫱🏻‍🫲🏿hao" && c.markedCaret == "🫱🏻‍🫲🏿".utf16.count)
        #expect(c.handle(.space) == .commit("🫱🏻‍🫲🏿好"))
        #expect(!engine.learned)
    }

    @Test func scrollJumpColumnNumbersAndShortLastRowShareTheSameSnapshot() throws {
        let engine = BrowserEngine()
        let c = Composition(engine: engine)
        for ch in "xi'an" { _ = c.handle(.character(ch)) }
        _ = c.handle(.categorize(.emoji))
        #expect(engine.query == "xi'an")
        let grid = CandidateLayout(session: c, available: 397, limit: 9, catalog: nil)
        #expect(grid.size == CGSize(width: 397, height: 182) && grid.more)
        #expect(grid.rows.count == 456 && c.visibleDigitCount == 9)
        let lines = GridMotion.rows(in: grid, first: 230)
        #expect(lines.map(\.id) == Array(229...235))
        for line in lines {
            #expect(line.cells.map(\.number) == Array(1...9))
            #expect(line.cells.reduce(CGFloat.zero) { $0 + $1.width } == 377)
            #expect(grid.rows.indexOfRow(startingAt: line.id * 9) == line.id)
        }
        #expect(grid.rows.indexOfRow(startingAt: 19) == nil)
        let wheel = try #require(grid.rows.emojiScroll(first: 0, selection: 8, by: 1))
        #expect(wheel.first == 1 && wheel.selection == 17)
        let end = try #require(grid.rows.emojiScroll(first: 1, selection: 17, by: 800))
        #expect(end.first == 451 && end.selection == 4_067)
        #expect(grid.rows.emojiScroll(first: end.first, selection: end.selection, by: 1) == nil)
        _ = c.handle(.highlight(end.selection))
        for _ in 0..<4 { _ = c.handle(.page(1)) }
        #expect(c.selection == 4_099 && c.rowIndex == 455)
        #expect(c.pageStart == 4_095 && c.visibleDigitCount == 5)
        let last = try #require(grid.rows.last?.cells.last)
        #expect(last.id == c.selection && last.number == 5)
        #expect(grid.focusFrame(selection: last.id, row: 455, start: 451)?.minY == 114)
        #expect(c.handle(.character("5")) == .commit(last.text))
        #expect(!engine.learned)
    }

    @Test func compactWidthsRespectNumberLimitAndClosingResetsTheHitMap() {
        let c = Composition(engine: BrowserEngine())
        _ = c.handle(.character("n"))
        _ = c.handle(.categorize(.emoji))
        for (width, limit, count) in [(397, 5, 5), (320, 9, 7), (160, 7, 3), (12, 9, 1)] {
            let grid = CandidateLayout(session: c, available: CGFloat(width), limit: limit, catalog: nil)
            #expect(grid.rows.first?.cells.count == count && c.visibleDigitCount == count)
            #expect(grid.rows.first?.cells.allSatisfy { $0.width > 0 } == true)
        }
        _ = c.handle(.highlight(3_500))
        _ = c.handle(.toggleExpansion)
        #expect(!c.expanded && c.category == .frequency && c.selection == 0)
        #expect(c.handle(.space) == .commit("好"))
    }

    @Test func nativeKeyEventsBrowseTheShippedTableAndInsertTheWholeSequence() throws {
        _ = NSApplication.shared
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Lexicon.build(tsv: "ni\t你\t500\nhao\t好\t400\nni hao\t你好\t900", to: file)
        let runtime = try Runtime(lexicon: Lexicon(url: file), testMode: true)
        runtime.panel.alphaValue = 0.001
        runtime.panel.ignoresMouseEvents = true
        let editor = TrialEditor(frame: NSRect(x: 0, y: 0, width: 500, height: 100))
        let session = InputSession(client: editor, runtime: runtime)
        defer { session.hide() }
        func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: code))
            #expect(session.handle(event))
        }
        for ch in "nihao" { session.send(.character(ch)) }
        try press(125)
        try press(48, .shift)
        try press(48, .shift)
        let c = session.composition
        #expect(c.category == .emoji && c.expanded && runtime.panel.isVisible)
        #expect(c.candidates.count > 3_900 && editor.string == "ni hao")
        // Deliver only to the test panel. No event is posted to the system.
        let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                         wheel1: -112, wheel2: 0, wheel3: 0))
        runtime.panel.sendEvent(try #require(NSEvent(cgEvent: wheel)))
        #expect(c.rowIndex > 0)
        session.send(.character("z"))
        #expect(c.category == .emoji && c.candidates.count > 3_900 && c.rowIndex == 0)
        try press(51)
        #expect(c.category == .emoji && editor.string == "ni hao")
        let hand = "🫱🏻‍🫲🏿"
        let id = try #require(c.candidates.firstIndex { $0.text == hand })
        session.send(.highlight(id))
        let digit = id - c.pageStart + 1
        try #require((1...9).contains(digit))
        session.send(.character(Character(String(digit))))
        #expect(!c.isActive && !runtime.panel.isVisible)
        #expect(editor.string.utf8.elementsEqual(hand.utf8))
        #expect(editor.selectedRange() == NSRange(location: hand.utf16.count, length: 0))
    }
}
