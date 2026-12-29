import KeyboardCore
import KeyboardPinyin
import Testing

struct PunctuationTests {
    let session: Composition

    init() throws {
        session = Composition(engine: try PinyinEngine(lexicon: testLexicon()))
    }

    @Test func nativeSymbolRows() {
        // Unshifted keys, then Shift + number row and Shift + punctuation.
        for (keys, output) in [
            (#"`-=[]\;',./"#, ["·", "-", "=", "【", "】", "、", "；", "‘", "，", "。", "/"]),
            (#"~!@#$%^&*()_+"#, ["～", "！", "@", "#", "¥", "%", "……", "&", "*", "（", "）", "——", "+"]),
            (#"{}|:"<>?"#, ["「", "」", "｜", "：", "“", "《", "》", "？"])
        ] {
            #expect(keys.count == output.count)
            for (key, symbol) in zip(keys, output) {
                let result = session.handle(.character(key))
                #expect(result == (symbol == String(key) ? .pass : .commit(symbol)))
            }
        }
        #expect(session.handle(.character("'")) == .commit("’"))
        #expect(session.handle(.character("\"")) == .commit("”"))
        #expect(session.handle(.character("…")) == .commit("……"))
        session.usePunctuation = false
        for key in #"`-=[]\;',./~!@#$%^&*()_+{}|:"<>?"# {
            #expect(session.handle(.character(key)) == .pass)
        }
    }

    @Test func symbolsConfirmCandidatesAndPreserveManualSelection() {
        for (key, output) in zip(#"`\;,%&*~!$^(){}|:"<>?"#,
            ["·", "、", "；", "，", "%", "&", "*", "～", "！", "¥", "……", "（", "）", "「", "」", "｜", "：", "“", "《", "》", "？"]) {
            session.type("nihao")
            #expect(session.handle(.character(key)) == .commit("你好" + output))
        }
        session.type("ni")
        #expect(session.handle(.move(1)) == .refresh)
        #expect(session.handle(.character("{")) == .commit("拟「"))
        session.type("v")
        #expect(session.handle(.character("[")) == .refresh)
        #expect(session.handle(.space) == .commit("v"))
        session.type("ni")
        #expect(session.handle(.toggleExpansion) == .refresh)
        #expect(session.handle(.character("-")) == .refresh)
        #expect(!session.isLiteral && session.expanded)
        #expect(session.handle(.enter) == .commit("你"))
    }

    @Test func decimalsAndTimesFollowTheCaret() {
        #expect(session.handle(.character("9")) == .pass)
        #expect(session.handle(.character(":")) == .pass)
        #expect(session.handle(.character(":"), precedingDigit: true) == .pass)
        #expect(session.handle(.character(","), precedingDigit: true) == .commit("，"))
        #expect(session.handle(.character("1")) == .pass)
        #expect(session.handle(.character("."), precedingDigit: false) == .commit("。"))
        #expect(session.handle(.keypadDecimal) == .pass)
        #expect(session.handle(.literal("2")) == .refresh)
        session.type("hao")
        #expect(session.handle(.space) == .commit("2号"))
        session.type("nihao")
        #expect(session.handle(.keypadDecimal) == .refresh)
        #expect(session.display == "ni hao .")
        #expect(session.handle(.space) == .commit("你好."))
    }

    @Test func periodIsEditableAndPartOfTheSameCommit() {
        for (key, expected) in [(InputKey.space, "你好。"), (.enter, "nihao。"),
                                (.character("1"), "你好。"), (.character(","), "你好。，")] {
            session.type("nihao.")
            #expect(session.display == "ni hao 。")
            #expect(session.markedCaret == 8 && session.hasPendingPeriod)
            #expect(session.handle(key) == .commit(expected))
            #expect(!session.isActive && !session.hasPendingPeriod)
        }
        session.type("nihao.")
        #expect(session.handle(.backspace) == .refresh)
        #expect(session.display == "ni hao")
        #expect(session.handle(.space) == .commit("你好"))
        session.type("nihao.")
        #expect(session.handle(.cancel) == .clear)
        session.type("nihao")
        #expect(session.handle(.shortenSegment) == .refresh)
        #expect(session.handle(.character(".")) == .refresh)
        #expect(session.display == "ni 。 hao")
        #expect(session.handle(.space) == .commit("你。好"))
        session.usePunctuation = false
        session.type("nihao.")
        #expect(session.handle(.space) == .commit("你好."))
    }

    @Test func nameCandidatesConsumeOnlyCompleteReadings() throws {
        let engine = try PinyinEngine(lexicon: testLexicon("""
            she shi du\t摄氏度\t800
            jian tou\t箭头\t700
            cheng hao\t称号\t900
            cheng hao\t乘号\t400
            dui\t对\t600
            """))
        for (code, symbol) in [("sheshidu", "°C"), ("jiantou", "→"), ("chenghao", "×"), ("dui", "✅")] {
            let items = engine.convert(code).candidates
            #expect(items.first?.text != symbol)
            #expect(items.contains(Candidate(symbol, consumed: code.count)))
        }
        #expect(!engine.convert("sheshid").candidates.contains { $0.text == "°C" })
        #expect(!engine.convert("duijiantou").candidates.contains { $0.text == "→" })
    }

    @Test(arguments: ["nihao@example.com", "nihao-wo", "nihao_wo", "nihao#abc", "nihao+wo", "nihao/wo", "nihao.com", "nihao.."])
    func latinContinuationsStayEditable(_ spelling: String) {
        session.type(spelling)
        #expect(session.isLiteral && session.candidates.isEmpty)
        #expect(session.display == spelling)
        #expect(session.handle(.space) == .commit(spelling))
        #expect(!session.isLiteral && !session.isActive)
        session.type("nihao@")
        #expect(session.handle(.backspace) == .refresh)
        #expect(!session.isLiteral && session.display == "ni hao")
        #expect(session.handle(.space) == .commit("你好"))
    }
}
