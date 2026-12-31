import Foundation
import Testing
import KeyboardCore
@testable import KeyboardPinyin

struct PersonalModelTests {
    private final class Scratch {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        var base: URL { url.appending(path: "personal-model.json") }
        var scene: URL { url.appending(path: "personal-scenarios.json") }
        init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: url) }
    }

    private func words() throws -> Lexicon {
        try testLexicon("""
            shi jie\t世界\t40000
            shi jie\t视界\t4000
            shi jie\t师姐\t2000
            dai ma\t代码\t12576
            jian pan\t键盘\t21709
            """)
    }

    private func candidates() -> [Candidate] {
        ["世界", "视界", "师姐"].map { Candidate($0, consumed: 6) }
    }

    @Test(arguments: [false, true])
    func firstUndoErasesBothFilesIncludingAnAlreadyFlushedScenario(_ flush: Bool) throws {
        let scratch = try Scratch()
        let engine = PinyinEngine(lexicon: try words())
        try engine.configurePersonalization(directory: scratch.url, enabled: true, scenarios: true)
        engine.learningEnabled = true
        engine.scenario = .development
        let undo = try #require(engine.learnConfirmed(input: "shijie", text: "视界", after: "图像处理", rejected: "世界"))
        if flush {
            engine.flushPersonalization()
            #expect(FileManager.default.fileExists(atPath: scratch.scene.path))
        }
        undo()
        undo()
        engine.flushPersonalization()
        #expect(!FileManager.default.fileExists(atPath: scratch.base.path))
        #expect(!FileManager.default.fileExists(atPath: scratch.scene.path))
    }

    @Test func onlyRepeatedExplicitRejectionsCanVetoAndAcceptanceClearsThePenalty() throws {
        let scratch = try Scratch()
        let model = PersonalModel(directory: scratch.url, lexicon: try words(), scenarios: false)
        func first() -> String? {
            var row = candidates()
            model.rank(&row, input: "shijie", after: "", scenario: .general, learned: false)
            return row.first?.text
        }
        for i in 1...2 {
            _ = model.learn(input: "shijie", text: "师姐", after: "", rejected: "世界", scenario: .general, correct: true)
            #expect(first() == (i == 1 ? "世界" : "师姐"))
        }
        _ = model.learn(input: "shijie", text: "世界", after: "", rejected: nil, scenario: .general, correct: true)
        #expect(first() == "世界")
        model.flush()
    }

    @Test func immediateUndoIsTransientAndScopedToSpellingAndContext() throws {
        let scratch = try Scratch()
        let model = PersonalModel(directory: scratch.url, lexicon: try words(), scenarios: true)
        for i in 1...2 {
            let undo = try #require(model.learn(input: "shijie", text: "世界", after: "图像处理", rejected: nil,
                                                  scenario: .chat, correct: true))
            undo()
            var row = candidates()
            model.rank(&row, input: "shijie", after: "图像处理", scenario: .chat, learned: false)
            #expect(row.first?.text == (i == 1 ? "世界" : "视界"))
        }
        for (context, scene) in [("图像处理", InputScenario.development), ("自然环境", .chat)] {
            var row = candidates()
            model.rank(&row, input: "shijie", after: context, scenario: scene, learned: false)
            #expect(row.first?.text == "世界")
        }
        for _ in 0..<2 {
            model.learn(input: "s", text: "世界", after: "图像处理", rejected: nil, scenario: .chat, correct: true)?()
        }
        var passive = ["世界", "师姐"]
        model.predict(&passive, after: "图像处理", scenario: .chat)
        #expect(passive.first == "世界")
        model.flush()
    }

    @Test func longContextWordModelRestartsAndRejectsStaleUndo() throws {
        let scratch = try Scratch()
        let lexicon = try words()
        let model = PersonalModel(directory: scratch.url, lexicon: lexicon, scenarios: false)
        let left = "今天我们正在测试"
        let other = "同事想要继续讨论"
        let first = try #require(model.learn(input: nil, text: "个性化推荐", after: left, rejected: nil,
                                               scenario: .general, correct: true))
        for _ in 0..<2 {
            _ = model.learn(input: nil, text: "个性化推荐", after: left, rejected: nil, scenario: .general, correct: true)
        }
        first()
        model.flush()
        let data = try String(contentsOf: scratch.base, encoding: .utf8)
        #expect(!data.contains(left) && !data.contains("正在测试"))
        #expect(!FileManager.default.fileExists(atPath: scratch.scene.path))
        let reopened = PersonalModel(directory: scratch.url, lexicon: lexicon, scenarios: false)
        var row = ["系统", "接口"]
        #expect(reopened.predict(&row, after: other, scenario: .general) == 0)
        #expect(row == ["系统", "接口"])
        #expect(reopened.predict(&row, after: left, scenario: .general) == 1)
        #expect(row == ["个性化推荐", "系统", "接口"])
        #expect(reopened.predict(&row, after: left, scenario: .general) == 1)
    }

    @Test func repairEvidenceTransfersToAnotherWordOnlyAfterThreeAcceptedEdits() throws {
        let scratch = try Scratch()
        let model = PersonalModel(directory: scratch.url, lexicon: try words(), scenarios: false)
        func score() -> Double {
            var edits = [Lexicon.Correction(text: "键盘", edit: .swap, score: 8, frequency: 200)]
            model.calibrate(&edits)
            return edits[0].score
        }
        for _ in 0..<3 {
            _ = model.learn(input: "diama", text: "代码", after: "", rejected: nil, scenario: .general, correct: false)
        }
        #expect(score() == 8)
        for _ in 0..<2 {
            _ = model.learn(input: "diama", text: "代码", after: "", rejected: nil, scenario: .general, correct: true)
        }
        #expect(score() == 8)
        let undo = try #require(model.learn(input: "diama", text: "代码", after: "", rejected: nil,
                                            scenario: .general, correct: true))
        #expect(score() > 8 && score() < 9)
        undo()
        #expect(score() == 8)
        model.flush()
    }

    @Test func maliciousOrFutureProfilesFailClosedAndSymlinksAreNotFollowed() throws {
        let scratch = try Scratch()
        let invalid = Data("{\"version\":99}".utf8)
        try invalid.write(to: scratch.base)
        try FileManager.default.createSymbolicLink(at: scratch.scene, withDestinationURL: scratch.base)
        let model = PersonalModel(directory: scratch.url, lexicon: try words(), scenarios: true)
        _ = model.learn(input: "shijie", text: "师姐", after: "认识", rejected: nil, scenario: .chat, correct: true)
        model.flush()
        #expect(try Data(contentsOf: scratch.base) == invalid)
        #expect(throws: (any Error).self) { try PersonalModel.remove(in: scratch.url, scenariosOnly: true) }
        #expect(try Data(contentsOf: scratch.base) == invalid)
    }

    @Test func learningNeverDisplacesProtectedReadings() throws {
        let scratch = try Scratch()
        let model = PersonalModel(directory: scratch.url, lexicon: try words(), scenarios: true)
        for _ in 0..<5 {
            _ = model.learn(input: "shijie", text: "视界", after: "镜头", rejected: "世界", scenario: .chat, correct: true)
        }
        for alternative in [Candidate("视界", consumed: 3), Candidate("视界", consumed: 6, isSupplementary: true)] {
            let baseline = [Candidate("世界", consumed: 6), alternative]
            var row = baseline
            model.rank(&row, input: "shijie", after: "镜头", scenario: .chat, learned: false)
            #expect(row == baseline)
        }
        model.flush()
    }
}

extension PersonalModelTests {
    @Test func ambiguousInitialsRetainContextAndThePriorWithoutOverridingManualPhrases() throws {
        let scratch = try Scratch()
        let lexicon = try testLexicon("""
            can kao\t参考\t20000
            ci ku\t词库\t100
            shu ru fa\t输入法\t9000
            """)
        let dictionary = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Data/Language/contexts.kbl")
        let store = LearningStore(url: scratch.url.appending(path: "learned.json"))
        let engine = PinyinEngine(lexicon: lexicon, learning: store)
        defer { engine.flushPersonalization(); store.flush() }
        engine.languageModel = try AssociationModel(url: dictionary)
        engine.learningEnabled = true
        try engine.configurePersonalization(directory: scratch.url, enabled: true, scenarios: false)
        _ = engine.learnConfirmed(input: "ck", text: "参考", after: "图书资料")
        let row = engine.convert("ck", preceding: "输入法", afterDeletion: false).candidates
        #expect(row.first == Candidate("词库", consumed: 2))
        #expect(row.prefix(5).contains(Candidate("参考", consumed: 2)))
        #expect(Set(row.map(\.text)).count == row.count)
        #expect(engine.convert("ck").candidates.first?.text == "参考")
        engine.personal = PersonalDictionary([("ck", "人工指定")])
        #expect(engine.convert("ck", preceding: "输入法", afterDeletion: false).candidates.first?.text == "人工指定")
    }

    @Test func repeatedRejectionsOfACorrectionAreReversibleAndSurviveRestart() throws {
        let scratch = try Scratch()
        let lexicon = try words()
        let model = PersonalModel(directory: scratch.url, lexicon: lexicon, scenarios: false)
        for _ in 0..<3 {
            _ = model.learn(input: "diama", text: "嗲吗", after: "", rejected: "代码", scenario: .general, correct: true)
        }
        model.flush()
        let reopened = PersonalModel(directory: scratch.url, lexicon: lexicon, scenarios: false)
        var edits = [Lexicon.Correction(text: "键盘", edit: .swap, score: 8, frequency: 200),
                     Lexicon.Correction(text: "键盘", edit: .extra, score: 8, frequency: 200)]
        reopened.calibrate(&edits)
        #expect(edits.first?.edit == .extra && edits.first?.score == 8)
        #expect(edits.last?.edit == .swap && (edits.last?.score ?? 8) < 8)
    }
}

extension PersonalModelTests {
    @Test func successivePrefixesReuseOnlyMatchingContextAndSceneEvidence() throws {
        let scratch = try Scratch()
        let lexicon = try words()
        let training = PersonalModel(directory: scratch.url, lexicon: lexicon, scenarios: true)
        let context = "今天我们正在测试"
        for _ in 0..<3 {
            _ = training.learn(input: "shijie", text: "视界", after: context, rejected: nil,
                               scenario: .development, correct: false)
            _ = training.learn(input: "shijie", text: "师姐", after: context, rejected: nil,
                               scenario: .chat, correct: false)
        }
        training.flush()
        let warm = PersonalModel(directory: scratch.url, lexicon: lexicon, scenarios: true)
        func first(_ model: PersonalModel, _ prefix: String, _ scenario: InputScenario, _ left: String) -> String? {
            var row = candidates().map { Candidate($0.text, consumed: prefix.utf8.count) }
            model.rank(&row, input: prefix, after: left, scenario: scenario, learned: false)
            return row.first?.text
        }
        for scenario in [InputScenario.development, .chat, .general] {
            let cold = PersonalModel(directory: scratch.url, lexicon: lexicon, scenarios: true)
            for prefix in ["sh", "shi", "shij", "shiji", "shijie", "shiji"] {
                // Change the control's context to invalidate the cached rows.
                _ = first(cold, prefix, scenario, "计划旅行")
                #expect(first(warm, prefix, scenario, context) == first(cold, prefix, scenario, context))
            }
            var words = ["世界", "视界", "师姐"]
            warm.predict(&words, after: context, scenario: scenario)
            #expect(first(warm, "sh", scenario, "无关前文") == "世界")
            #expect(first(warm, "sh", scenario, "a测试") == "世界")
        }
        #expect(first(warm, "sh", .chat, context) == "师姐")
        #expect(first(warm, "sh", .development, context) == "视界")
    }

    @Test func confirmationAndUndoInvalidateCachedHistoryWithoutFlushing() throws {
        let scratch = try Scratch()
        let model = PersonalModel(directory: scratch.url, lexicon: try words(), scenarios: true)
        let context = "调整镜头"
        func first() -> String? {
            var row = ["世界", "师姐", "视界"]
            model.predict(&row, after: context, scenario: .development)
            return row.first
        }
        _ = model.learn(input: nil, text: "视界", after: context, rejected: nil, scenario: .development, correct: false)
        #expect(first() == "世界")
        let undo = try #require(model.learn(input: nil, text: "视界", after: context, rejected: nil,
                                            scenario: .development, correct: false))
        #expect(first() == "视界")
        #expect(first() == "视界")
        undo()
        #expect(first() == "世界")
        model.flush()
    }

    @Test func isolatedSceneSuffixAndProtectedRepairsCannotBecomeFirst() throws {
        let scratch = try Scratch()
        let model = PersonalModel(directory: scratch.url, lexicon: try words(), scenarios: true)
        for _ in 0..<4 {
            _ = model.learn(input: "shijie", text: "视界", after: "新", rejected: nil, scenario: .chat, correct: false)
        }
        var suggestions: [String] = []
        model.predict(&suggestions, after: "新", scenario: .chat)
        #expect(suggestions.isEmpty)
        var row = candidates()
        model.rank(&row, input: "shijie", after: "新", scenario: .chat, learned: false) { $0 != "视界" }
        #expect(row.first?.text == "世界")
        model.flush()
    }
}
