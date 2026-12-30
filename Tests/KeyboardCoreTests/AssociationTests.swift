import Foundation
import KeyboardCore
@testable import KeyboardPinyin
import Testing

struct AssociationTests {
    private let url = URL(filePath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Data/Language/contexts.kbl")

    private func engine() throws -> PinyinEngine {
        let engine = PinyinEngine(lexicon: try testLexicon("""
            wo\t我\t1192789
            wo xiang\t我想\t15660
            he\t和\t700000
            he\t喝\t36000
            kai\t开\t18000
            da kai\t打开\t4000
            wan xiao\t玩笑\t610
            wei xin\t微信\t800
            xiang qu\t想去\t2787
            xiao qian bi ji\t削铅笔机\t1
            bei jing\t北京\t90000
            ke le\t可乐\t400
            ju\t句\t500
            ju\t局\t400
            xi\t西\t900
            an\t安\t600
            xi an\t西安\t100
            xian\t先\t500
            """))
        engine.languageModel = try AssociationModel(url: url)
        return engine
    }

    @Test func readOnlyAndIsolatedByComposition() throws {
        let e = try engine()
        let left = Composition(engine: e), right = Composition(engine: e)
        left.context = "我想"
        left.type("he")
        right.type("he")
        #expect(left.candidates.first?.text == "喝")
        #expect(right.candidates.first?.text == "和")
        #expect(left.handle(.space) == .commit("喝"))
        #expect(left.context == "我想")
        #expect(right.context.isEmpty)
        #expect(e.convert("he").candidates.first?.text == "和")
        #expect(e.convert("wx", preceding: "打开", afterDeletion: false).candidates.first?.text == "微信")
    }

    @Test func multipleEdgesAndMixedSpelling() throws {
        let e = try engine()
        #expect(e.convert("woxianghekele").candidates.first == Candidate("我想喝可乐", consumed: 13))
        let mixed = e.convert("woxqbj")
        #expect(mixed.candidates.first == Candidate("我想去北京", consumed: 6))
        #expect(mixed.markedText == "wo x q b j")
        #expect(mixed.candidates.contains(where: { $0.text == "我削铅笔机" }))
        #expect(Set(mixed.candidates.map(\.text)).count == mixed.candidates.count)
    }

    @Test func customCodesAliasesAndSeparatorsArePreserved() throws {
        let e = try engine()
        func convert(_ code: String) -> Conversion {
            e.convert(code, preceding: "我想", afterDeletion: false)
        }
        #expect(convert("ju").candidates == convert("jv").candidates)
        #expect(convert("xi'an").candidates.first == Candidate("西安", consumed: 5))
        e.personal = PersonalDictionary([("he", "合同附件"), ("jv", "我的短语")])
        #expect(convert("he").candidates.first?.text == "合同附件")
        #expect(convert("jv").candidates.first?.text == "我的短语")
        #expect(convert("ju").candidates.first?.text != "我的短语")
        #expect(e.convert("he", preceding: "我想", afterDeletion: true).match == .preferred)
    }

    @Test func predictionBoundsAndFallback() throws {
        let e = try engine()
        #expect(e.predictions(after: "", limit: 3).isEmpty)
        #expect(e.predictions(after: "今天。", limit: 9).isEmpty)
        #expect(e.predictions(after: "今天", limit: -1).isEmpty)
        #expect(e.predictions(after: "今天", limit: 1) == ["天气"])
        let words = e.predictions(after: "谢谢", limit: Int.max)
        #expect(words.count <= 9 && words.first == "你")
        #expect(Set(words).count == words.count)
        e.languageModel = nil
        #expect(e.predictions(after: "今天", limit: 9).isEmpty)
        #expect(e.convert("he", preceding: "我想", afterDeletion: false).candidates == e.convert("he").candidates)
    }

    @Test func truncatedOrUnsupportedModelsFailClosed() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        for size in [0, 7, 31, 32, 128] {
            try Data(repeating: 255, count: size).write(to: file)
            #expect(throws: AssociationModel.Failure.self) { try AssociationModel(url: file) }
        }
    }
}
