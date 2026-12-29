import Foundation
import KeyboardCore
import KeyboardPinyin
import Testing

struct EditingTests {
    private let session: Composition
    private let engine: PinyinEngine
    private let data = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Data")

    init() throws {
        engine = try PinyinEngine(lexicon: testLexicon())
        session = Composition(engine: engine)
    }

    @Test func digitsUseTheInsertionPointAndRemainPartOfTheReading() {
        for digit in ["2", "0"] {
            session.type("nihao")
            #expect(session.handle(.shortenSegment) == .refresh)
            #expect(session.handle(.literal(digit)) == .refresh)
            #expect(session.display == "ni \(digit) hao" && session.markedCaret == 4)
            #expect(session.handle(.enter) == .commit("ni\(digit)hao"))
        }
        session.type("ni")
        #expect(session.handle(.literal("2")) == .refresh)
        session.type("hao")
        #expect(session.handle(.shortenSegment) == .refresh)
        #expect(session.markedCaret == 4)
        #expect(session.handle(.space) == .refresh)
        #expect(session.display == "你2hao")
        #expect(session.handle(.space) == .commit("你2号"))
    }

    @Test func toneBeforeADigitStillHasSelectableSyllables() throws {
        engine.catalog = try CharacterCatalog(url: data.appending(path: "characters.tsv"))
        session.type("ni")
        #expect(session.handle(.literal("2")) == .refresh)
        session.type("hao")
        #expect(session.handle(.cycleTone) == .refresh)
        #expect(session.display == "nī 2 hao")
        #expect(session.candidates.contains(Candidate("妮", consumed: 2)))
        #expect(try session.select("妮") == .refresh)
        #expect(session.display == "妮2 hao")
        #expect(session.handle(.space) == .commit("妮2号"))
    }

    @Test func expandedListAllowsNarrowingAndRestoresEmptyTabsForPunctuation() throws {
        engine.catalog = try CharacterCatalog(url: data.appending(path: "characters.tsv"))
        session.type("nihao")
        #expect(session.handle(.toggleExpansion) == .refresh)
        #expect(session.handle(.shortenSegment) == .refresh)
        #expect(session.expanded && session.markedCaret == 2)
        #expect(session.handle(.space) == .refresh)
        #expect(session.display == "你hao" && session.expanded)
        #expect(session.handle(.space) == .commit("你好"))
        session.type("nihao")
        #expect(session.handle(.categorize(.structure)) == .refresh)
        #expect(session.candidates.isEmpty)
        #expect(session.handle(.character(",")) == .commit("你好，"))
    }

    @Test func deletionAtAConfirmedBoundaryCanRecoverTheSpelling() {
        session.type("nihao")
        #expect(session.handle(.shortenSegment) == .refresh)
        #expect(session.handle(.space) == .refresh)
        #expect(session.handle(.shortenSegment) == .refresh)
        #expect(session.handle(.backspace) == .refresh)
        #expect(session.display == "ni hao" && session.markedCaret == 2)
        #expect(session.handle(.enter) == .commit("nihao"))
    }

    @Test func dotAndAddressRemainEditableAtTheActualCaret() {
        session.type("nihao.")
        #expect(session.handle(.shortenSegment) == .refresh)
        #expect(session.isLiteral && session.display == "nihao." && session.markedCaret == 5)
        #expect(session.handle(.backspace) == .refresh)
        #expect(session.display == "niha." && session.markedCaret == 4)
        #expect(session.handle(.enter) == .commit("niha."))
        session.type("nihao")
        #expect(session.handle(.shortenSegment) == .refresh)
        session.type(".")
        #expect(session.handle(.move(1)) == .refresh)
        #expect(session.display == "ni.hao" && session.markedCaret == 4)
        #expect(session.handle(.space) == .commit("ni.hao"))
        session.type("nihao")
        #expect(session.handle(.shortenSegment) == .refresh)
        session.type("@")
        #expect(session.display == "ni@hao" && session.markedCaret == 3)
        #expect(session.handle(.backspace) == .refresh)
        #expect(session.markedCaret == 2 && !session.isLiteral)
        #expect(session.handle(.space) == .commit("你好"))
        session.type("nihao@a")
        #expect(session.handle(.move(-1)) == .refresh)
        session.type("b")
        #expect(session.markedCaret == 1)
        #expect(session.handle(.character(",")) == .commit("bnihao@a，"))
        #expect(session.handle(.space) == .pass)
    }

    @Test func strokeTypingAndPersonalShortcutsShareTheNormalSession() throws {
        engine.strokes = try StrokeIndex(url: data.appending(path: "strokes.tsv"))
        session.type("unnzzsh")
        #expect(session.display == "画丶丶乛乛丨一")
        #expect(session.handle(.cycleTone) == .refresh)
        #expect(session.handle(.space) == .commit("字"))
        session.type("unxzzsh")
        #expect(session.handle(.character(",")) == .commit("字，"))
        session.type("unnzzsh")
        #expect(session.handle(.enter) == .commit("unnzzsh"))
        engine.personal = PersonalDictionary([("unnzzsh", "自定义")])
        session.type("unnzzsh")
        #expect(session.handle(.space) == .commit("自定义"))
    }
}

extension EditingTests {
    @Test func incompleteInitialDoesNotHideTheRestOfTheReading() {
        session.type("nihao")
        #expect(session.handle(.startOfSpelling) == .refresh)
        #expect(session.handle(.deleteForward) == .refresh)
        #expect(session.display == "i hao" && session.markedCaret == 0)
        #expect(session.handle(.space) == .commit("i好"))
        session.type("vni")
        #expect(session.handle(.space) == .commit("v你"))
        session.type("vv")
        #expect(session.display == "v v")
        #expect(session.handle(.space) == .commit("v v"))
        session.type("vv")
        #expect(session.handle(.enter) == .commit("vv"))
    }
}
