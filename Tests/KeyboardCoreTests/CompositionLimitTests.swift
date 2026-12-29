import KeyboardCore
import KeyboardPinyin
import Testing

struct CompositionLimitTests {
    let session: Composition

    init() throws {
        session = Composition(engine: try PinyinEngine(lexicon: testLexicon()), pageSize: 2)
    }

    private func checkOverflow(_ key: InputKey, appending suffix: String, to spelling: String) {
        #expect(session.raw == spelling && !session.isLiteral)
        #expect(session.handle(key) == .refresh)
        #expect(session.isLiteral && session.candidates.isEmpty)
        #expect(session.display == spelling + suffix)
        #expect(session.markedCaret == session.display.utf16.count)
        #expect(session.handle(.backspace) == .refresh)
        #expect(session.raw == spelling && !session.isLiteral)
        #expect(session.handle(key) == .refresh)
        #expect(session.handle(.enter) == .commit(spelling + suffix))
    }

    @Test func sixtyFifthLetterRemainsEditable() {
        let spelling = String(repeating: "ni", count: 32)
        session.type(spelling)
        checkOverflow(.character("h"), appending: "h", to: spelling)
    }

    @Test func thirtyThirdLiteralDigitRemainsEditable() {
        session.type("ni")
        for _ in 0..<32 {
            #expect(session.handle(.literal("2")) == .refresh)
        }
        checkOverflow(.literal("3"), appending: "3", to: "ni" + String(repeating: "2", count: 32))
    }

    @Test func apostrophesCanReachTheRawLimitBeforeTheLetterLimit() {
        let spelling = String(repeating: "ni'''", count: 25) + "ni"
        #expect(spelling.count == 127)
        session.type(spelling)
        checkOverflow(.character("a"), appending: "a", to: spelling)
    }

    @Test func literalCommitsAt512BytesIncludingTheLastKey() {
        let spelling = "ni@" + String(repeating: "a", count: 505) + "…"
        #expect(spelling.utf8.count == 511)
        session.type(spelling)
        #expect(session.isLiteral && session.display == spelling)
        #expect(session.handle(.character("z")) == .commit(spelling + "z"))
        #expect(!session.isActive && !session.isLiteral && session.display.isEmpty)
        session.type("ni")
        #expect(session.handle(.space) == .commit("你"))
    }

    @Test func switchingFromAnotherRowToAnAddressClearsTheSelection() {
        session.type("ni")
        #expect(session.handle(.toggleExpansion) == .refresh)
        session.setRows([0..<2, 2..<4, 4..<5])
        #expect(session.handle(.page(1)) == .refresh)
        #expect(session.expanded && session.selection == 2)
        #expect(session.handle(.character("@")) == .refresh)
        #expect(session.isLiteral && session.display == "ni@")
        #expect(!session.expanded && !session.navigating && session.candidates.isEmpty)
        #expect(session.selection == 0 && session.pageStart == 0)
        #expect(session.handle(.backspace) == .refresh)
        #expect(!session.isLiteral && session.display == "ni")
        #expect(session.selection == 0 && session.pageStart == 0)
        #expect(session.handle(.space) == .commit("你"))
    }
}
