import KeyboardCore
import KeyboardPinyin
import Testing

struct PinyinTests {
    let engine: PinyinEngine

    init() throws {
        engine = try PinyinEngine(lexicon: testLexicon())
    }

    @Test(arguments: [
        ("nihao", "你好"), ("nh", "你好"), ("nih", "你好"), ("nhao", "你好"),
        ("jsj", "计算机"), ("pingguogs", "苹果公司"), ("lv", "绿"),
        ("nihaoshijie", "你好世界"), ("xian", "先"), ("xi'an", "西安")
    ])
    func ranksFullMixedAndShortSpellings(code: String, text: String) {
        let result = engine.convert(code)
        #expect(result.candidates.first == Candidate(text, consumed: code.count))
        #expect(Set(result.candidates.map(\.text)).count == result.candidates.count)
    }

    @Test func explicitSyllableBoundaryControlsMatchingAndConsumedOffsets() {
        let result = engine.convert("xi'an")
        #expect(result.markedText == "xi' an")
        #expect(!result.candidates.contains { $0.text == "先" })
        #expect(result.candidates.contains(Candidate("西", consumed: 3)))
        #expect(engine.convert("xi'").markedText == "xi'")
        #expect(!engine.accepts("'", after: ""))
        #expect(engine.accepts("'", after: "xi'"))
        #expect(engine.accepts("'", after: "xi"))
    }

    @Test func repeatedApostrophesKeepTheirOffsetsAndActAsOneBoundary() {
        let session = Composition(engine: engine)
        session.type("xi''an")
        #expect(session.display == "xi'' an")
        #expect(session.candidates.first == Candidate("西安", consumed: 6))
        #expect(session.candidates.contains(Candidate("西", consumed: 4)))
        #expect(!session.candidates.contains { $0.text == "先" })
        #expect(session.handle(.enter) == .commit("xi''an"))
        session.type("nihao''")
        #expect(session.display == "ni hao''")
        #expect(session.handle(.space) == .commit("你好"))
        session.type("nihao''")
        #expect(session.handle(.enter) == .commit("nihao''"))
        session.type("nihao'")
        #expect(session.handle(.character(",")) == .commit("你好，"))
        #expect(engine.convert("''an").candidates.isEmpty)
        #expect(engine.convert("a" + String(repeating: "'", count: 127)).candidates.isEmpty)
    }

    @Test(arguments: [
        ("zh", "中", "最后"), ("ch", "吃", "才会"), ("sh", "是", "时候")
    ])
    func retroflexOnsetStaysTogetherUntilExplicitlySeparated(
        code: String, character: String, abbreviation: String
    ) throws {
        let engine = try PinyinEngine(lexicon: testLexicon("""
            zhong\t中\t1000
            chi\t吃\t1000
            shi\t是\t1000
            zui hou\t最后\t9000
            cai hui\t才会\t9000
            shi hou\t时候\t9000
            """))
        let result = engine.convert(code)
        #expect(result.markedText == code)
        #expect(result.candidates.first == Candidate(character, consumed: 2))
        #expect(result.candidates.prefix(7).contains(Candidate(abbreviation, consumed: 2)))
        let separated = code.prefix(1) + "'h"
        #expect(engine.convert(String(separated)).candidates.first == Candidate(abbreviation, consumed: 3))
    }

    @Test func unfinishedSyllablesStayAtTheEndAndDoNotStealCompletedWords() throws {
        let engine = try PinyinEngine(lexicon: testLexicon("""
            zhong\t中\t200000
            zhong ou\t中欧\t1300
            zhong guo\t中国\t106000
            zhong gu\t中古\t140
            shi\t是\t1180000
            shi hou\t时候\t20000
            zhong wen\t中文\t9300
            bei jing\t北京\t53000
            bei ji\t北极\t490
            ma\t吗\t800
            """))
        for code in ["zh", "zho", "zhon", "zhong"] {
            #expect(engine.convert(code).markedText == code)
            #expect(engine.convert(code).candidates.first?.text == "中")
        }
        let input = engine.convert("zhongwensh")
        #expect(input.markedText == "zhong wen sh")
        #expect(input.candidates.first?.text == "中文是")
        #expect(engine.convert("zhonggu").candidates.first?.text == "中国")
        #expect(engine.convert("zhonggu'ma").candidates.first?.text == "中古吗")
        #expect(engine.convert("beiji").candidates.first?.text == "北极")
        #expect(engine.convert("beijin").candidates.first?.text == "北京")
    }

    @Test func pageOneDoesNotPromoteWordsThatCutThroughASyllable() throws {
        let engine = try PinyinEngine(lexicon: testLexicon("""
            xian\t先\t84000
            xian\t线\t16000
            xian\t县\t7600
            xian\t现\t7000
            xi an\t西安\t5000
            xia\t下\t164000
            """))
        let candidates = engine.convert("xian").candidates
        #expect(candidates.prefix(5).last == Candidate("西安", consumed: 4))
        #expect(candidates.contains(Candidate("下", consumed: 3)))
    }

    @Test func middleInitialsAndDigraphsWorkInMixedPinyin() throws {
        let engine = try PinyinEngine(lexicon: testLexicon("""
            shu ru fa\t输入法\t8000
            zhong wen shu ru fa\t中文输入法\t2600
            bei jing\t北京\t53000
            bei jing da xue\t北京大学\t1150
            dong xi\t东西\t55000
            """))
        for code in ["shrf", "shurfa", "shu'r'fa", "sruf"] {
            #expect(engine.convert(code).candidates.first == Candidate("输入法", consumed: code.count))
        }
        #expect(engine.convert("zhongwenshuruf").candidates.first?.text == "中文输入法")
        #expect(engine.convert("beijingdx").candidates.first?.text == "北京大学")
    }

    @Test func personalEntriesOverrideAndCanBeRemovedWithoutChangingTheIndex() {
        engine.personal = PersonalDictionary([
            ("ni hao", "拟好"), ("ni'hao", "拟好"), ("ni", "🦊"), ("qp", "青苹")
        ])
        let matches = engine.convert("nihao").candidates.map(\.text)
        #expect(matches.first == "拟好")
        #expect(matches.contains("你好"))
        #expect(matches.filter { $0 == "拟好" }.count == 1)
        #expect(engine.convert("nh").candidates.first?.text == "拟好")
        #expect(engine.convert("ni'hao").candidates.first?.text == "拟好")
        #expect(engine.convert("ni").candidates.first == Candidate("🦊", consumed: 2))
        #expect(engine.convert("qp").candidates.first?.text == "青苹")
        engine.personal = PersonalDictionary()
        #expect(engine.convert("nihao").candidates.first?.text == "你好")
        #expect(engine.convert("qp").candidates.isEmpty)
    }

    @Test func emojiAndWordCompletionsNeverReplaceThePrimaryResult() throws {
        let lexicon = try testLexicon("kai xin\t开心\t1000\nkai xin guo\t开心果\t200")
        let choice = PinyinEngine(lexicon: lexicon).convert("kaixin")
        #expect(choice.candidates.prefix(3).map(\.text) == ["开心", "😁", "开心果"])
    }

    @Test func invalidAndOverlongCodesDoNotCreateCandidates() {
        for code in ["", "nǐ", "ni1", "'ni", String(repeating: "n", count: 65)] {
            #expect(engine.convert(code).candidates.isEmpty)
        }
        let longest = Array(repeating: "q", count: 64).joined(separator: "'")
        engine.personal = PersonalDictionary([(longest, "最长")])
        let session = Composition(engine: engine)
        session.type(longest)
        #expect(session.handle(.character("a")) == .refresh)
        #expect(session.candidates.isEmpty && session.display == longest + "a")
        #expect(session.handle(.backspace) == .refresh)
        #expect(session.raw == longest)
        #expect(session.handle(.space) == .commit("最长"))
    }
}
