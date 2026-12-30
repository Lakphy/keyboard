import Foundation
import Testing
import KeyboardCore
@testable import KeyboardPinyin

struct DiscoveredTermsTests {
    private func lexicon(extra: String = "") throws -> Lexicon {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Lexicon.build(tsv: """
            xing yun\t星云\t480
            xing\t星\t400
            yun\t云\t200
            dao\t岛\t50
            dao\t到\t1000
            yun dao\t运到\t1200
            ju\t橘\t100
            nv\t女\t2000
            nu\t怒\t120
            bei\t北\t400
            jing\t京\t400
            bei jing\t北京\t6000
            de\t的\t99000
            \(extra)
            """, to: url)
        return try Lexicon(url: url)
    }

    @discardableResult
    private func pair(_ terms: DiscoveredTerms, after context: String = "") -> (() -> Void)? {
        terms.learn(input: "xingyun", text: "星云", context: context)
        return terms.learn(input: "dao", text: "岛", context: String((context + "星云").suffix(48)))
    }

    private func row(_ terms: DiscoveredTerms, _ input: String) -> [String] {
        var result = ["首选", "候选甲", "候选乙", "候选丙"].map { Candidate($0, consumed: input.utf8.count) }
        terms.promote(&result, input: input)
        #expect(result.allSatisfy { $0.consumed == input.utf8.count })
        return result.map(\.text)
    }

    @Test func repeatedAdjacentSelectionsCreateOneVerifiedCompoundAndNoContextOnDisk() throws {
        let dictionary = try lexicon()
        let terms = DiscoveredTerms(lexicon: dictionary)
        pair(terms, after: "前文")
        #expect(terms.records.isEmpty)
        #expect(terms.revision == 0)
        #expect(!row(terms, "xyd").contains("星云岛"))
        terms.reset()
        pair(terms, after: String(repeating: "新", count: 48))
        #expect(terms.records.map(\.text) == ["星云岛"])
        #expect(terms.revision == 1)
        #expect(row(terms, "xingyundao").prefix(2) == ["首选", "星云岛"])
        #expect(row(terms, "xyd") == ["首选", "候选甲", "候选乙", "星云岛", "候选丙"])
        #expect(!row(terms, "xy").contains("星云岛"))
        let bytes = try JSONEncoder().encode(terms.records)
        let json = String(decoding: bytes, as: UTF8.self)
        #expect(!json.contains("前文") && !json.contains("新"))
        let restored = try JSONDecoder().decode([DiscoveredTerms.Record].self, from: bytes)
        let loaded = DiscoveredTerms(lexicon: dictionary, records: restored)
        #expect(row(loaded, "xyd") == row(terms, "xyd"))
        #expect(row(loaded, "xingyundao") == row(terms, "xingyundao"))
        let updated = try lexicon(extra: "xing yun dao\t星云岛\t150")
        #expect(DiscoveredTerms(lexicon: updated, records: restored).records.isEmpty)
    }

    @Test func repeatedJoinedConfirmationNeedsUniqueReadingsAndRespectsVAndSeparators() throws {
        let terms = try DiscoveredTerms(lexicon: lexicon())
        for _ in 0..<2 {
            terms.learn(input: "xing'yun'dao", text: "星云岛", context: "")
            terms.learn(input: "jvdao", text: "橘岛", context: "")
            terms.learn(input: "nvdao", text: "女岛", context: "")
        }
        #expect(terms.records.count == 3)
        #expect(row(terms, "xyd").contains("星云岛"))
        #expect(row(terms, "jvdao").contains("橘岛"))
        #expect(row(terms, "judao").contains("橘岛"))
        #expect(row(terms, "nvdao").contains("女岛"))
        #expect(!row(terms, "nudao").contains("女岛"))
        // Both 星 + 云岛 and 星云 + 岛 would be valid here.
        let ambiguous = try DiscoveredTerms(lexicon: lexicon(extra: "yun dao\t云岛\t510"))
        for _ in 0..<3 { ambiguous.learn(input: "xingyundao", text: "星云岛", context: "") }
        #expect(ambiguous.records.isEmpty)
    }

    @Test func shortcutsCorrectionsAndBrokenAdjacencyNeverInventAPronunciation() throws {
        let terms = try DiscoveredTerms(lexicon: lexicon())
        for _ in 0..<3 {
            for code in ["xy", "星云", "XingYun", "xingyn", "xi'ngyun", "x'ingyun", "xingyun'", "xing''yun"] {
                terms.learn(input: code, text: "星云", context: "")
                terms.learn(input: "dao", text: "岛", context: "星云")
            }
            terms.learn(input: "xingyun", text: "星云", context: "")
            terms.reset()
            terms.learn(input: "dao", text: "岛", context: "星云")
            terms.learn(input: "xingyun", text: "星云", context: "")
            terms.learn(input: "dao", text: "岛", context: "异星云")
            terms.learn(input: "xingyun", text: "星云", context: "")
            terms.learn(input: nil, text: "天气", context: "星云")
            terms.learn(input: "dao", text: "岛", context: "星云")
            terms.learn(input: "xingyun", text: "星云", context: "")
            terms.learn(input: "de", text: "的", context: "星云")
            terms.learn(input: "bei", text: "北", context: "")
            terms.learn(input: "jing", text: "京", context: "北")
            terms.learn(input: "nudao", text: "女岛", context: "")
            terms.learn(input: "xingyun'dao", text: "星云🧪", context: "")
        }
        #expect(terms.records.isEmpty)
        pair(terms)
        #expect(terms.records.isEmpty)
    }

    @Test func undoRestoresPendingAndActiveTermsAndCannotRepeat() throws {
        let terms = try DiscoveredTerms(lexicon: lexicon())
        let first = try #require(pair(terms))
        first()
        let stale = try #require(pair(terms))
        #expect(terms.records.isEmpty)
        let promotion = try #require(pair(terms))
        stale()
        #expect(terms.records.first?.support == 2)
        promotion()
        promotion()
        #expect(terms.records.isEmpty && terms.revision == 2)
        #expect(!row(terms, "xyd").contains("星云岛"))
        pair(terms)
        let snapshot = terms.records
        let next = try #require(pair(terms))
        #expect(terms.records.first?.support == 3)
        next()
        #expect(terms.records == snapshot)
    }

    @Test func badSnapshotCannotForgeSpellingOrOverrideAnExistingSpan() throws {
        let dictionary = try lexicon()
        let valid = DiscoveredTerms.Record(text: "星云岛", spelling: "xingyundao", split: 2, cut: 7, support: 4)
        let records: [DiscoveredTerms.Record] = [
            .init(text: "女岛", spelling: "nudao", split: 1, cut: 2, support: 2),
            .init(text: "星云岛", spelling: "xingyundao", split: 5, cut: 7, support: 2),
            .init(text: "星云岛", spelling: "xingyundao", split: 2, cut: Int.max, support: 2),
            .init(text: "星云岛", spelling: "xingyundao", split: 2, cut: 7, support: 1),
            .init(text: "北京", spelling: "beijing", split: 1, cut: 3, support: 2),
            valid, valid
        ]
        let terms = DiscoveredTerms(lexicon: dictionary, records: records)
        #expect(terms.records == [valid])
        var result = [Candidate("首选", consumed: 3), Candidate("次选", consumed: 3), Candidate("星云岛", consumed: 2)]
        let original = result
        terms.promote(&result, input: "xyd")
        #expect(result == original)
        result[2] = Candidate("星云岛", consumed: 3)
        terms.promote(&result, input: "xyd")
        terms.promote(&result, input: "xyd")
        #expect(result.map(\.text) == ["首选", "星云岛", "次选"])
    }

    @Test func fullStoreOnlyEvictsOnPromotionAndRestoresItsExactOrderOnUndo() throws {
        let left = (0..<32).map { String(UnicodeScalar(0x6600 + $0)!) }
        let right = (0..<32).map { String(UnicodeScalar(0x7000 + $0)!) }
        let extra = left.map { "zhu\t\($0)\t100" } + right.map { "dong\t\($0)\t100" }
        let dictionary = try lexicon(extra: extra.joined(separator: "\n"))
        var records = [DiscoveredTerms.Record]()
        for a in left {
            for b in right {
                records.append(.init(text: a + b, spelling: "zhudong", split: 1, cut: 3, support: 2))
            }
        }
        #expect(records.count == DiscoveredTerms.capacity)
        let terms = DiscoveredTerms(lexicon: dictionary, records: records)
        pair(terms)
        #expect(terms.records == records)
        let undo = try #require(pair(terms))
        #expect(terms.records.count == records.count)
        #expect(terms.records.first == records[1])
        #expect(terms.records.last?.text == "星云岛")
        undo()
        #expect(terms.records == records)
        #expect(!row(terms, "xyd").contains("星云岛"))
    }

    @Test func explicitFullSpellingFeedsInitialsAfterRestartAndNeverPreemptsManualEntries() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let dictionary = try lexicon(extra: "xin yi dai\t新一代\t8000")
        let learning = LearningStore(url: directory.appending(path: "learned.json"))
        defer { learning.clear() }
        let engine = PinyinEngine(lexicon: dictionary, learning: learning)
        engine.learningEnabled = true
        try engine.configurePersonalization(directory: directory, enabled: true, scenarios: false)
        for _ in 0..<2 {
            _ = engine.learnConfirmed(input: "xingyundao", text: "星云岛", after: "")
        }
        engine.flushPersonalization()
        #expect(engine.convert("xingyundao").candidates.first?.text == "星云岛")
        let reopened = PinyinEngine(lexicon: dictionary)
        try reopened.configurePersonalization(directory: directory, enabled: true, scenarios: false)
        #expect(!reopened.convert("xyd").candidates.contains { $0.text == "星云岛" })
        reopened.learningEnabled = true
        let row = reopened.convert("xyd").candidates
        #expect(row.first?.text == "新一代")
        #expect(row.contains(Candidate("星云岛", consumed: 3)))
        reopened.personal = PersonalDictionary([("xyd", "手动词")])
        #expect(reopened.convert("xyd").candidates.first?.text == "手动词")
    }
}
