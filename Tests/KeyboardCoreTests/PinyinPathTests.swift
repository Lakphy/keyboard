import Foundation
import KeyboardCore
import KeyboardPinyin
import Testing

struct PinyinPathTests {
    @Test func digraphsMixIndependentlyWithFullAndPartialSyllables() throws {
        let engine = try PinyinEngine(lexicon: testLexicon("""
            shen zhen che zhan\t深圳车站\t1500
            shen zhen che shi\t深圳车市\t800
            """))
        for code in ["shzhchzh", "shzhchezh", "shenzchzh", "sh'zh'ch'zha", "szchezha"] {
            #expect(engine.convert(code).candidates.first == Candidate("深圳车站", consumed: code.count))
        }
        #expect(engine.convert("shzhchzh").markedText == "sh zh ch zh")
    }

    @Test func fullSentenceAlternativesReplaceOneWordAndKeepTheRest() throws {
        let engine = try PinyinEngine(lexicon: testLexicon("""
            wo yao\t我要\t50000
            yu ding\t预定\t3000
            yu ding\t预订\t2400
            yu ding\t鱼丁\t2
            ji piao\t机票\t3000
            """))
        let code = "woyaoyu'dingjipiao"
        let result = engine.convert(code)
        #expect(result.candidates.first == Candidate("我要预定机票", consumed: code.count))
        #expect(result.candidates.dropFirst().prefix(2) == [
            Candidate("✈️", consumed: code.count, isSupplementary: true),
            Candidate("我要预订机票", consumed: code.count)
        ])
        #expect(!result.candidates.contains { $0.text == "我要鱼丁机票" })
        #expect(result.candidates.contains(Candidate("我要", consumed: 5)))
    }

    @Test func incompleteFinalSyllableKeepsBothPlausibleReadings() throws {
        let engine = try PinyinEngine(lexicon: testLexicon("""
            wo xi huan\t我喜欢\t8000
            ping gu\t评估\t4000
            ping guo\t苹果\t16000
            """))
        #expect(engine.convert("pinggu").candidates.prefix(2).map(\.text) == ["评估", "苹果"])
        let code = "woxihuanpinggu"
        let pending = engine.convert(code)
        #expect(pending.candidates.prefix(2).map(\.text) == ["我喜欢评估", "我喜欢苹果"])
        #expect(pending.candidates.prefix(2).allSatisfy { $0.consumed == code.count })
        #expect(engine.convert(code + "o").candidates.first?.text == "我喜欢苹果")
    }

    @Test func deletingACharacterRecoversAnExactSuffixBehindTheCompletion() throws {
        let engine = try PinyinEngine(lexicon: testLexicon("""
            kan\t看\t8000
            xin wen\t新闻\t40000
            xin we\t新威\t100
            """))
        #expect(engine.convert("kanxinwe").candidates.first?.text == "看新闻")
        #expect(engine.convert("kanxinwe", context: .afterDeletion).candidates.first?.text == "看新威")
    }

    @Test func secondaryEmojiRemainInTheirOwnCategory() throws {
        let engine = try PinyinEngine(lexicon: testLexicon("shi\t食\t5000\nshi\t匙\t1000"))
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try "食\t184\t9\t2\t\n匙\t21\t11\t0\t".write(to: file, atomically: true, encoding: .utf8)
        engine.catalog = try CharacterCatalog(url: file)
        let original = engine.convert("shi")
        #expect(original.candidates.map(\.text) == ["食", "匙"])
        let emoji = engine.refine(original, tone: 0, category: .emoji)
        let firstPage = emoji.candidates.prefix(18).map(\.text)
        #expect(firstPage.contains("🍽️") && firstPage.contains("🥄"))
    }
}
