import KeyboardCore
import KeyboardPinyin
import Testing

struct CompositionTests {
    let session: Composition

    init() throws {
        session = Composition(engine: try PinyinEngine(lexicon: testLexicon()), pageSize: 2)
    }

    @Test func idleKeysPassThroughAndEscapeClearsOnlyActiveText() {
        for key: InputKey in [.space, .enter, .cancel, .backspace, .move(1), .page(1), .toggleExpansion,
                              .character("1"), .character("A")] {
            #expect(session.handle(key) == .pass)
        }
        session.type("nihao")
        #expect(session.raw == "nihao")
        #expect(session.display == "ni hao")
        #expect(session.handle(.toggleExpansion) == .refresh)
        #expect(session.expanded)
        #expect(session.handle(.cancel) == .clear)
        #expect(!session.expanded)
        #expect(session.display.isEmpty)
        #expect(session.candidates.isEmpty)
        #expect(!session.isActive)
        #expect(session.handle(.cancel) == .pass)
    }

    @Test func returnAndSpaceHandleRawAndConvertedText() {
        session.type("nihao")
        #expect(session.handle(.enter) == .commit("nihao"))
        session.type("nihao")
        #expect(session.handle(.space) == .commit("你好"))
        session.type("qq")
        #expect(session.candidates.isEmpty)
        #expect(session.handle(.space) == .commit("qq"))
        session.type("q")
        #expect(session.handle(.backspace) == .clear)
        #expect(session.endComposition() == .pass)
    }

    @Test func digitsArePageRelativeAndNeverCommitMissingItems() {
        session.type("ni")
        #expect(session.handle(.character("=")) == .refresh)
        #expect(session.pageStart == 2)
        #expect(session.selection == 2)
        #expect(session.handle(.character("]")) == .refresh)
        #expect(session.pageStart == 4)
        #expect(session.handle(.page(1)) == .refresh)
        #expect(session.handle(.character("2")) == .refresh)
        #expect(session.selection == 4)
        #expect(session.handle(.character("-")) == .refresh)
        #expect(session.pageStart == 2)
        #expect(session.handle(.character("3")) == .refresh)
        #expect(session.handle(.character("2")) == .commit("妮"))
        #expect(session.pageStart == 0)
        #expect(session.selection == 0)
    }

    @Test func navigationIsClampedAndHighlightSelectsGlobally() {
        session.pageSize = -10
        #expect(session.pageSize == 1)
        session.pageSize = 20
        #expect(session.pageSize == 9)
        session.type("ni")
        #expect(session.handle(.move(-1)) == .refresh)
        #expect(session.selection == 0)
        #expect(session.handle(.move(90)) == .refresh)
        #expect(session.selection == 4)
        #expect(session.handle(.highlight(1)) == .refresh)
        #expect(session.handle(.highlight(50)) == .refresh)
        #expect(session.handle(.select(-1)) == .refresh)
        #expect(session.selection == 1)
        #expect(session.handle(.space) == .commit("拟"))
    }

    @Test func partialConfirmationAndUndoPreserveExactKeystrokes() throws {
        session.type("ni'haoshijie")
        #expect(try session.select("拟") == .refresh)
        #expect(session.raw == "haoshijie")
        #expect(session.display == "拟hao shi jie")
        #expect(try session.select("号") == .refresh)
        #expect(session.display == "拟号shi jie")
        #expect(session.handle(.undoSelection) == .refresh)
        #expect(session.display == "拟hao shi jie")
        #expect(session.handle(.undoSelection) == .refresh)
        #expect(session.raw == "ni'haoshijie")
        #expect(session.display == "ni' hao shi jie")
        #expect(session.handle(.backspace) == .refresh)
        #expect(session.raw == "ni'haoshiji")
    }

    @Test func deleteAppendedLettersBeforeUndoingASelection() throws {
        session.type("nihao")
        #expect(try session.select("泥") == .refresh)
        session.type("a")
        #expect(session.handle(.backspace) == .refresh)
        #expect(session.display == "泥hao")
        #expect(session.handle(.backspace) == .refresh)
        #expect(session.display == "泥ha")
        #expect(session.handle(.undoSelection) == .refresh)
        #expect(session.raw == "niha")
    }

    @Test func focusChangeCommitsOnlyChosenPartsAndRawRemainder() throws {
        session.type("nihao")
        #expect(try session.select("泥") == .refresh)
        #expect(session.endComposition() == .commit("泥hao"))
        #expect(session.endComposition() == .pass)
        session.type("hao")
        #expect(session.handle(.space) == .commit("好"))
    }

    @Test func punctuationHandlesQuotesDecimalsAndCurrentSelection() {
        #expect(session.handle(.character("3")) == .pass)
        #expect(session.handle(.character(".")) == .pass)
        #expect(session.handle(.character(".")) == .commit("。"))
        #expect(session.handle(.character("\"")) == .commit("“"))
        session.type("ni")
        #expect(session.handle(.move(1)) == .refresh)
        #expect(session.handle(.character(",")) == .commit("拟，"))
        #expect(session.handle(.character("\"")) == .commit("”"))
        session.usePunctuation = false
        #expect(session.handle(.character("!")) == .pass)
        session.type("hao")
        #expect(session.handle(.character("?")) == .commit("好?"))
    }

    @Test func backspaceDoesNotPutTheDeletedSyllableBack() throws {
        let engine = PinyinEngine(lexicon: try testLexicon("""
            ni\t你\t973526
            ha\t哈\t5000
            ni hao\t你好\t20728
            """))
        let session = Composition(engine: engine)
        session.type("niha")
        #expect(session.candidates.first?.text == "你好")
        session.type("o")
        #expect(session.handle(.backspace) == .refresh)
        #expect(session.display == "ni ha")
        #expect(session.candidates.first?.text == "你哈")
        #expect(session.candidates.contains(Candidate("你好", consumed: 4)))
        #expect(session.handle(.space) == .commit("你哈"))
    }

    @Test func optionNumbersRemainBetweenPhoneticRuns() {
        session.type("ni")
        #expect(session.handle(.literal("2")) == .refresh)
        #expect(session.display == "ni 2")
        #expect(session.candidates.first == Candidate("你2", consumed: 3))
        session.type("hao")
        #expect(session.display == "ni 2 hao")
        #expect(session.handle(.space) == .commit("你2号"))
        session.type("ni")
        #expect(session.handle(.literal("2")) == .refresh)
        #expect(session.handle(.literal("3")) == .refresh)
        session.type("h")
        #expect(session.handle(.backspace) == .refresh)
        #expect(session.display == "ni 23")
        #expect(session.handle(.backspace) == .refresh)
        #expect(session.display == "ni 2")
        #expect(session.handle(.enter) == .commit("ni2"))
    }

    @Test func collapseKeepsSelectionInsideTheCompactRow() {
        session.type("ni")
        #expect(session.handle(.toggleExpansion) == .refresh)
        session.setRows([0..<2, 2..<4, 4..<5])
        #expect(session.handle(.page(1)) == .refresh)
        #expect(session.selection == 2)
        #expect(session.handle(.toggleExpansion) == .refresh)
        #expect(!session.expanded)
        #expect(session.handle(.space) == .commit("你"))
    }

    @Test func independentClientsCanShareAnEngine() throws {
        let engine = try PinyinEngine(lexicon: testLexicon())
        let first = Composition(engine: engine)
        let second = Composition(engine: engine)
        first.type("ni")
        second.type("hao")
        #expect(first.handle(.character("2")) == .commit("拟"))
        #expect(second.display == "hao")
        #expect(second.handle(.space) == .commit("好"))
    }

    @Test func alternateEngineConsumesRawCharactersAndRejectsBadCandidateLengths() throws {
        final class KanaFixture: ConversionEngine {
            let language = "ja"
            func accepts(_ character: Character, after input: String) -> Bool { character == "か" }
            func convert(_ input: String) -> Conversion {
                Conversion(markedText: "「" + input + "」", candidates: [
                    Candidate("", consumed: 1), Candidate("×", consumed: 0),
                    Candidate("×", consumed: input.count + 1), Candidate("科", consumed: 1)
                ])
            }
        }
        let kana = Composition(engine: KanaFixture())
        kana.type("かか")
        #expect(kana.candidates == [Candidate("科", consumed: 1)])
        #expect(try kana.select("科") == .refresh)
        #expect(kana.raw == "か")
        #expect(kana.display == "科「か」")
        #expect(kana.handle(.space) == .commit("科科"))
    }
}

extension CompositionTests {
    @Test func shortenSegmentCanConfirmOnlyTheIntendedPrefix() {
        session.type("nihaoshijie")
        #expect(session.handle(.shortenSegment) == .refresh)
        #expect(session.handle(.shortenSegment) == .refresh)
        #expect(session.display == "ni hao shi jie")
        #expect(session.candidates.first == Candidate("你好", consumed: 5))
        #expect(session.handle(.space) == .refresh)
        #expect(session.display == "你好shi jie")
        #expect(session.handle(.space) == .commit("你好世界"))
    }

    @Test func leftCyclesWithoutDestroyingSpellingOrSeparator() {
        session.type("ni'hao")
        #expect(session.handle(.shortenSegment) == .refresh)
        #expect(session.candidates.first == Candidate("你", consumed: 3))
        #expect(session.handle(.shortenSegment) == .refresh)
        #expect(session.candidates.first == Candidate("你好", consumed: 6))
        #expect(session.handle(.enter) == .commit("ni'hao"))
    }
}
