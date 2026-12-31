import Foundation
import KeyboardCore
@testable import KeyboardPinyin
import Testing

struct ForgetWordTests {
    private let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)

    @Test func spellingRemovesLeadersAndRivalsAcrossCodesWithoutLosingWeakAlternatives() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "learned.json")
        let store = LearningStore(url: url)
        for word in ["拟", "妮", "泥"] { store.record(input: "ni", text: word) }
        store.record(input: "n", text: "泥")
        store.record(input: "n", text: "你")
        store.record(input: "ni'", text: "泥")
        store.flush()
        let undo = try #require(store.record(input: "ni", text: "泥"))
        store.forget("泥")
        undo()
        #expect(store.ranked(for: "ni") == ["妮", "拟"])
        store.flush()
        let restored = LearningStore(url: url)
        #expect(restored.ranked(for: "ni") == ["妮", "拟"])
        #expect(restored.ranked(for: "n") == ["你"])
        #expect(restored.ranked(for: "ni'").isEmpty)
        #expect(try !String(contentsOf: url, encoding: .utf8).contains("泥"))
    }

    @Test func deletingWhileLearningIsPausedDoesNotReactivateTheStore() {
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "learned.json")
        let store = LearningStore(url: url)
        store.record(input: "ni", text: "泥")
        store.record(input: "ni", text: "拟")
        store.setActive(false)
        store.forget("拟")
        #expect(store.ranked(for: "ni").isEmpty)
        #expect(store.record(input: "ni", text: "妮") == nil)
        #expect(LearningStore(url: url).ranked(for: "ni") == ["泥"])
        store.setActive(true)
        #expect(store.ranked(for: "ni") == ["泥"])
    }

    @Test func continuationRemovesEverySuffixAndDerivedWordBoost() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "continuations.json")
        let store = ContinuationMemory(url: url)
        let word = AssociationModel.history("攀岩")
        let other = AssociationModel.history("散步")
        for _ in 0..<2 {
            store.record(after: "上个周末", text: "散步")
            store.record(after: "上个周末", text: "攀岩")
            store.record(after: "户外活动", text: "攀岩")
        }
        #expect(store.familiarWords().strength(word) > 0)
        let undo = try #require(store.learn(after: "上个周末", text: "攀岩", reversible: true))
        store.forget("攀岩")
        undo()
        #expect(store.familiarWords().strength(word) == 0)
        #expect(store.familiarWords().strength(other) > 0)
        #expect(store.recentWords()?.boost(word) == 0)
        store.flush()
        let restored = ContinuationMemory(url: url)
        #expect(restored.predictions(after: "上个周末", baseline: [], limit: 9) == ["散步"])
        #expect(restored.predictions(after: "周末", baseline: [], limit: 9) == ["散步"])
        #expect(restored.predictions(after: "户外活动", baseline: [], limit: 9).isEmpty)
        #expect(try !String(contentsOf: url, encoding: .utf8).contains("攀岩"))
    }

    @Test func longDeletionInvalidatesUndoWithoutRemovingASharedFourCharacterSuffix() throws {
        let store = ContinuationMemory()
        let left = "今天去"
        let undo = try #require(store.learn(after: left, text: "室内攀岩", reversible: true))
        store.forget("去室内攀岩")
        undo()
        #expect(store.predictions(after: left, baseline: [], limit: 9) == ["室内攀岩"])
        #expect(store.recentWords()?.boost(AssociationModel.history("室内攀岩")) ?? 0 > 0)
    }

    private func lexicon() throws -> Lexicon {
        try testLexicon("""
            xing yun\t星云\t300
            ju\t橘\t200
            dao\t岛\t100
            """)
    }

    @Test func termDiscoveryDropsOnlyTheMatchingPendingObservation() throws {
        let terms = try DiscoveredTerms(lexicon: lexicon())
        for _ in 0..<2 {
            terms.forget("星云岛")
            terms.learn(input: "xingyundao", text: "星云岛", context: "")
            terms.learn(input: "judao", text: "橘岛", context: "")
        }
        #expect(terms.records.map(\.text) == ["橘岛"])
    }

    @Test func separateConfirmationsCannotRecreateABlockedCompound() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try PersonalModel(directory: directory, lexicon: lexicon(), scenarios: false)
        for _ in 0..<3 {
            _ = model.learn(input: "xingyun", text: "星云", after: "", rejected: nil,
                            scenario: .general, correct: false)
            _ = model.learn(input: "dao", text: "岛", after: "星云", rejected: nil,
                            scenario: .general, correct: false, isBlocked: { $0 == "星云岛" })
        }
        #expect(model.terms.records.isEmpty)
        model.flush()
        let json = try String(contentsOf: directory.appending(path: "personal-model.json"), encoding: .utf8)
        #expect(!json.contains("星云岛"))
    }

    @Test func personalRowsStrikesAndBothTermIndexesForgetTheSameWord() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let dictionary = try lexicon()
        let model = PersonalModel(directory: directory, lexicon: dictionary, scenarios: true)
        let context = "我们的假期"
        func predictions(_ source: PersonalModel) -> [String] {
            var row = ["计划"]
            source.predict(&row, after: context, scenario: .chat)
            return row
        }
        for _ in 0..<2 {
            _ = model.learn(input: "judao", text: "橘岛", after: "旅行", rejected: "星云岛",
                            scenario: .development, correct: false)
            _ = model.learn(input: "xingyundao", text: "星云岛", after: context, rejected: nil,
                            scenario: .chat, correct: false)
            model.learn(input: "xyd", text: "星云岛", after: "秋日", rejected: nil,
                        scenario: .chat, correct: false)?()
        }
        #expect(model.vetoesForecast("星云岛", input: "xyd", after: "秋日", scenario: .chat))
        let undo = try #require(model.learn(input: nil, text: "星云岛", after: context, rejected: nil,
                                            scenario: .chat, correct: false))
        #expect(predictions(model).first == "星云岛")
        #expect(model.terms.records.count == 2)
        model.forget("星云岛")
        undo()
        #expect(!model.vetoesForecast("星云岛", input: "xyd", after: "秋日", scenario: .chat))
        #expect(predictions(model) == ["计划"])
        for code in ["xingyundao", "xyd"] {
            var row = [Candidate("首选", consumed: code.utf8.count)]
            model.terms.promote(&row, input: code)
            #expect(row.count == 1)
        }
        model.flush()
        for name in ["personal-model.json", "personal-scenarios.json"] {
            let json = try String(contentsOf: directory.appending(path: name), encoding: .utf8)
            #expect(!json.contains("星云岛"))
            #expect(json.contains("橘岛"))
        }
        let restored = PersonalModel(directory: directory, lexicon: dictionary, scenarios: true)
        #expect(restored.terms.records.map(\.text) == ["橘岛"])
        #expect(predictions(restored) == ["计划"])
    }

    @Test func adaptationRemovesOnlyOneSessionAndArchivedProfile() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "topic-profiles.json")
        let memory = OnlineAdaptation(url: url)
        let context = "坐飞机出差旅行要提前购买机票去"
        func scores(_ model: OnlineAdaptation) -> [String: Float] {
            model.topicScores(for: ["北京", "上海"], after: context, model: nil)
        }
        for _ in 0..<2 {
            _ = memory.learn(text: "北京", after: context)
            _ = memory.learn(text: "上海", after: context)
        }
        memory.flush()
        #expect(scores(memory).count == 2)
        let undo = try #require(memory.learn(text: "北京", after: context))
        memory.forget("北京")
        undo()
        #expect(memory.count == 1)
        #expect(scores(memory)["北京"] == nil)
        memory.flush()
        let restored = OnlineAdaptation(url: url)
        #expect(scores(restored)["北京"] == nil)
        #expect(scores(restored)["上海"] != nil)
    }
}
