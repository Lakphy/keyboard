import Foundation
import KeyboardCore
import KeyboardPinyin
import Testing

struct MixedDecodingTests {
    private func makeEngine() throws -> PinyinEngine {
        let engine = PinyinEngine(lexicon: try testLexicon("""
            wo xiang\t我想\t15660
            he\t和\t700000
            he\t喝\t36000
            ke le\t可乐\t400
            cha\t茶\t1300
            hao\t好\t65000
            hui\t会\t120000
            dao\t到\t200000
            jia\t家\t17000
            ji\t几\t10000
            a\t啊\t700000
            hua shi\t化石\t5000
            he shui\t喝水\t1000
            chu fa\t出发\t4600
            chi fan\t吃饭\t2300
            he tong\t合同\t11875
            tong\t同\t87000
            bian hao\t编号\t3612
            bian hao\t变好\t184
            """))
        let root = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        engine.languageModel = try AssociationModel(url: root.appending(path: "Data/Language/contexts.kbl"))
        return engine
    }

    @Test func isolatedInitialUsesBothNeighbors() throws {
        let engine = try makeEngine()
        let phrase = engine.convert("woxianghkele")
        #expect(phrase.markedText == "wo xiang h ke le")
        #expect(phrase.candidates.first == Candidate("我想喝可乐", consumed: 12))
        #expect(engine.convert("woxianghcha").candidates.first?.text == "我想喝茶")
        #expect(engine.convert("woxiangh").candidates.first == Candidate("我想喝", consumed: 8))
        #expect(engine.convert("he").candidates.first?.text == "和")
        #expect(engine.convert("woxiangvcha").candidates.allSatisfy { $0.text != "我想喝茶" })
    }

    @Test func syllableBoundariesAndPersonalEntriesArePreserved() throws {
        let engine = try makeEngine()
        #expect(engine.convert("daojia").markedText == "dao jia")
        #expect(engine.convert("dao'ji'a").candidates.first?.text == "到几啊")
        engine.personal = PersonalDictionary([("woxianghcha", "自定义短语")])
        #expect(engine.convert("woxianghcha").candidates.first?.text == "自定义短语")
    }

    @Test func writtenCompoundSurvivesConversationBias() throws {
        let engine = try makeEngine()
        #expect(engine.convert("hetongbianhao").candidates.first == Candidate("合同编号", consumed: 13))
    }

    @Test func adjacentInitialPairsUseTheFirstWordAsContext() throws {
        let engine = try makeEngine()
        #expect(engine.convert("hs").candidates.first?.text == "化石")
        #expect(engine.convert("cf").candidates.first?.text == "出发")
        let water = engine.convert("wxhs")
        #expect(water.candidates.first == Candidate("我想喝水", consumed: 4))
        #expect(water.candidates.contains(Candidate("我想化石", consumed: 4)))
        #expect(engine.convert("wxcf").candidates.first == Candidate("我想吃饭", consumed: 4))
    }
}
