import Foundation
import KeyboardCore
@testable import KeyboardPinyin
import Testing

struct WeightedReadingTests {
    @Test func exactForwardFrontiersSurviveSuffixEditsOnly() throws {
        let engine = PinyinEngine(lexicon: try testLexicon("""
            wo\t我\t721000
            wo\t握\t8500
            xi huan\t喜欢\t150000
            ping guo\t苹果\t80000
            ping guo\t评估\t800
            shang hai\t上海\t50000
            bei jing\t北京\t90000
            bei jing\t背景\t13000
            """))
        let root = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let model = try AssociationModel(url: root.appending(path: "Data/Language/contexts.kbl"))
        engine.languageModel = model
        let session = SpellingSession(engine: engine)
        @discardableResult
        func compare(_ text: String, after prefix: String = "", delete: Bool = false) -> Int {
            let fresh = engine.convert(text, preceding: prefix, afterDeletion: delete)
            let cached = session.convert(text, preceding: prefix, afterDeletion: delete)
            #expect(cached.candidates == fresh.candidates)
            #expect(cached.markedText == fresh.markedText)
            #expect(cached.match == fresh.match)
            return session.graph.reusedPaths
        }
        #expect(compare("woxihuanpingguo") == 0)
        #expect(compare("woxihuanbeijing") > 0)
        #expect(compare("woxihuanbeijing", after: "今天") == 0)
        #expect(compare("woxihuanbeijing", after: "今天") > 0)
        engine.languageModel = model
        #expect(compare("woxihuanbeijing", after: "今天") == 0)
        for text in ["woxihuanpingguo", "woxihuanbj", "woxihuanshanghai", "wo'xihuan'sh"] {
            for n in 1...text.count { compare(String(text.prefix(n))) }
            for n in (1..<text.count).reversed() { compare(String(text.prefix(n)), delete: true) }
        }
        engine.personal = PersonalDictionary([("xi huan", "专用")])
        compare("woxihuanbeijing")
        engine.personal = PersonalDictionary()
        compare("woxihuanbeijing")
        session.reset()
        #expect(compare("woxihuanbeijing") == 0)
    }

    @Test func competingSourcesUseOneMarginRegardlessOfProposalOrder() {
        let repair = Lexicon.Correction(text: "代码", edit: .swap, score: 9.5, frequency: 1000)
        let refined = Lexicon.Completion(text: "打码", score: 14, lift: 3, mask: 5)
        for reversed in [false, true] {
            var row = [Candidate("嗲吗", consumed: 5)]
            var offers = WeightedReadings(count: 5)
            if reversed { offers.repair(repair, floor: 0) }
            offers.completion(refined, longer: false, floor: 0)
            if !reversed { offers.repair(repair, floor: 0) }
            #expect(offers.resolve(&row, beam: []) == nil)
            #expect(row.first?.text == "嗲吗")
            #expect(Set(row.map(\.text)) == ["嗲吗", "代码", "打码"])
        }
    }

    @Test func onlyWinningRefinementChangesSegmentation() {
        var row = [Candidate("本机", consumed: 3), Candidate("北", consumed: 2)]
        var offers = WeightedReadings(count: 3)
        offers.completion(.init(text: "北京", score: 14, lift: 6, mask: 5), longer: false, floor: 0)
        offers.repair(.init(text: "北", edit: .missing, score: 18, frequency: 14000), floor: 0)
        offers.completion(.init(text: "北京大学", score: 28, lift: 9, mask: 0), longer: true, floor: 0)
        offers.completion(.init(text: "北京", score: 11, lift: 3, mask: 3), longer: false, floor: 2)
        #expect(offers.resolve(&row, beam: []) == 5)
        #expect(row == [Candidate("北京", consumed: 3), Candidate("本机", consumed: 3),
                        Candidate("北", consumed: 2), Candidate("北京大学", consumed: 3, isSupplementary: true)])
    }
}
