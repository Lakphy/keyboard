import Foundation
import KeyboardCore
@testable import KeyboardPinyin
import Testing

struct SentenceAlternativesTests {
    private func engine() throws -> PinyinEngine {
        let words = try testLexicon("""
            wo men\t我们\t160000
            yi qi\t一起\t200000
            qu ba\t去吧\t4000
            quan bu\t全部\t25000
            ta\t他\t880000
            ta\t她\t750000
            shi\t是\t980000
            wo de\t我的\t660000
            tong xue\t同学\t10000
            tou xiang\t头像\t6000
            tian xin\t甜心\t5000
            tie xin\t贴心\t3000
            zhe\t这\t890000
            zhe ge\t这个\t500000
            gai xiang mu\t该项目\t500
            xiang mu\t项目\t15000
            hen hao\t很好\t80000
            """)
        let root = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let engine = PinyinEngine(lexicon: words)
        engine.languageModel = try AssociationModel(url: root.appending(path: "Data/Language/contexts.kbl"))
        return engine
    }

    @Test func interleavedSpellingCanMoveAWordBoundaryWithoutMovingASyllable() throws {
        let engine = try engine()
        let code = "zhegxiangmhenh"
        let row = engine.convert(code)
        #expect(row.markedText == "zhe g xiang m hen h")
        #expect(row.candidates.first == Candidate("这个项目很好", consumed: code.count))
        #expect(row.candidates.contains(Candidate("这该项目很好", consumed: code.count)))
        #expect(engine.convert("zhegexiangmuhenhao").candidates.first?.text == "这个项目很好")
        engine.personal = PersonalDictionary([(code, "自定义短语")])
        #expect(engine.convert(code).candidates.first == Candidate("自定义短语", consumed: code.count))
    }

    @Test func strongCrossBoundaryEvidenceProtectsACollocation() throws {
        let engine = try engine()
        let code = "womenyiqiqb"
        let row = engine.convert(code)
        #expect(row.candidates.first == Candidate("我们一起去吧", consumed: code.count))
        #expect(row.candidates.contains(Candidate("我们一起全部", consumed: code.count)))
    }

    @Test func ambiguousPrefixKeepsAnIndependentContextForTheTail() throws {
        let engine = try engine()
        let code = "tashiwodetx"
        let row = engine.convert(code)
        #expect(row.markedText == "ta shi wo de t x")
        #expect(row.candidates.first == Candidate("他是我的同学", consumed: code.count))
        #expect(row.candidates.prefix(5).contains(Candidate("她是我的同学", consumed: code.count)))
        #expect(Set(row.candidates.map(\.text)).count == row.candidates.count)
        #expect(engine.convert("tashiwode'tx").markedText == "ta shi wo de' t x")
        #expect(engine.convert(code, preceding: "", afterDeletion: true).candidates.first?.text == "他是我的头像")
    }
}
