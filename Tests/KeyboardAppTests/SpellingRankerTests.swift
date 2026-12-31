import Foundation
import KeyboardCore
import KeyboardPinyin
import Testing
@testable import keyboard

struct SpellingRankerTests {
    private let engine: PinyinEngine

    init() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Lexicon.build(tsv: """
            bei jing\t北京\t45000
            bei jing\t背景\t1500
            bei jin\t被禁\t1200
            bei\t北\t1000
            jing\t京\t1000
            jin\t金\t900
            chong qing\t重庆\t5500
            zhong qing\t重庆\t2000
            ju li\t距离\t1200
            ju li\t举例\t330
            """, to: file)
        engine = try PinyinEngine(lexicon: Lexicon(url: file))
    }

    private func ranked(_ code: String, _ scores: [String: Double]) -> Composition {
        let session = Composition(engine: engine)
        session.context = "更换桌面"
        for c in code { _ = session.handle(.character(c)) }
        let ranker = SpellingRanker(scores: scores, lexicon: engine.lexicon)
        ranker.apply(to: session, engine: engine)
        return session
    }

    @Test func onlyVerifiedReadingsWithAnUnambiguousModelLeadCanWin() {
        for code in ["beijing", "bj"] {
            let row = ranked(code, ["背景": -1, "北京": -6, "编剧": -0.5])
            #expect(row.candidates.first?.text == "背景")
            #expect(row.candidates.filter { $0.text == "背景" }.count == 1)
            #expect(!row.candidates.contains { $0.text == "编剧" })
            #expect(row.handle(.space) == .commit("背景"))
            #expect(ranked(code, ["背景": -3, "北京": -3.2]).candidates.first?.text == "北京")
            #expect(ranked(code, ["背景": -.infinity]).candidates.first?.text == "北京")
        }
        #expect(ranked("bei'jing", ["背景": -1]).candidates.first?.text == "北京")
        #expect(ranked("beijin", ["背景": -1]).candidates.first?.text == "被禁")
        #expect(ranked("jvli", ["举例": -1]).candidates.first?.text == "举例")
    }

    @Test func repairsAreBoundedAndNeverRewriteTheLiteralSpelling() throws {
        let reading = try #require(engine.lexicon.forecastReadings(for: "背景").first)
        for raw in ["beijign", "beijjing", "beijng", "beijimg"] {
            let keys = Array(raw.utf8)
            #expect(reading.match(keys, allowInitials: false, allowRepair: true) == .correction)
            #expect(reading.match(keys, allowInitials: false, allowRepair: false) == nil)
        }
        for raw in ["beiji", "beijin", "beijxng", "beiijingg", "bg", ""] {
            #expect(reading.match(Array(raw.utf8), allowInitials: true, allowRepair: true) == nil)
        }
        let repaired = ranked("beijign", ["背景": -1])
        #expect(repaired.candidates.first?.text == "背景")
        #expect(repaired.handle(.enter) == .commit("beijign"))
        engine.correctionEnabled = false
        #expect(ranked("beijign", ["背景": -1]).candidates == ranked("beijign", [:]).candidates)
    }

    @Test func polyphonicWordsOnlyOfferAttestedWholeReadings() {
        let entries = engine.lexicon.forecastReadings(for: "重庆")
        for code in ["chongqing", "zhongqing", "cq", "zq"] {
            #expect(entries.contains { $0.match(Array(code.utf8), allowInitials: true, allowRepair: false) != nil })
        }
        for word in ["重", "重庆a", "重庆重庆重", "不存在", "🚗"] {
            #expect(engine.lexicon.forecastReadings(for: word).isEmpty)
        }
    }

    @Test func repeatedUndoRejectsEvenAHighProbabilitySuggestionInThatContext() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        engine.learningEnabled = true
        try engine.configurePersonalization(directory: directory, enabled: true, scenarios: true)
        engine.scenario = .development
        for _ in 0..<2 {
            let undo = try #require(engine.learnConfirmed(input: "beijing", text: "背景", after: "更换桌面"))
            undo()
        }
        #expect(ranked("beijing", ["背景": -1]).candidates.first?.text == "北京")
        engine.scenario = .chat
        #expect(ranked("beijing", ["背景": -1]).candidates.first?.text == "背景")
        engine.flushPersonalization()
    }
}
