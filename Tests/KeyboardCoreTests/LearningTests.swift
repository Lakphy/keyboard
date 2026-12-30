import Foundation
import Testing
import KeyboardCore
@testable import KeyboardPinyin

struct LearningTests {
    private let file = URL.temporaryDirectory.appending(path: UUID().uuidString)

    @Test func undoAtCapacityRestoresEvictedSpellingAndAgeAcrossRestart() throws {
        let store = LearningStore(url: file)
        defer { store.clear() }
        for i in 0..<LearningStore.capacity {
            let code = [i / 676, (i / 26) % 26, i % 26].map { UInt8(97 + $0) }
            for _ in 0..<2 { store.record(input: String(decoding: code, as: UTF8.self), text: "原词") }
        }
        #expect(store.preferred(for: "aaa") == "原词")
        let undo = try #require(store.record(input: "xin", text: "新词"))
        #expect(store.preferred(for: "aaa") == nil)
        store.flush()
        undo()
        #expect(store.preferred(for: "xin") == nil)
        #expect(store.preferred(for: "aaa") == "原词")
        store.flush()
        let reopened = LearningStore(url: file)
        #expect(reopened.preferred(for: "aaa") == "原词")
        #expect(reopened.preferred(for: "xin") == nil)
        reopened.record(input: "aaa", text: "原词")
        reopened.record(input: "xin", text: "新词")
        #expect(reopened.preferred(for: "aaa") == "原词")
        #expect(reopened.preferred(for: "aab") == nil)
        reopened.flush()
    }

    @Test func onlyRepeatedSpellingsOutliveTheOriginalAgingWindow() throws {
        let store = LearningStore(url: file)
        defer { store.clear() }
        for _ in 0..<2 { store.record(input: "jianpan", text: "键盘") }
        store.record(input: "ni", text: "妮")
        for _ in 0..<2_048 { store.record(input: "hao", text: "好") }
        let reverse = try #require(store.record(input: "hao", text: "好"))
        #expect(store.preferred(for: "ni") == nil)
        reverse()
        #expect(store.preferred(for: "ni") == "妮")
        store.record(input: "hao", text: "好")
        store.flush()
        let reopened = LearningStore(url: file)
        #expect(reopened.preferred(for: "ni") == nil)
        #expect(reopened.preferred(for: "jianpan") == "键盘")
    }

    @Test func evictionUpdatesAndUndoAgreeWithReferenceOrder() {
        var index = MemoryEvictions()
        var reference = [String: UInt64]()
        for step in 0..<800 {
            let key = String((step * 61) % 103)
            let priority = step.isMultiple(of: 7) ? nil : UInt64(step * 37 % 19)
            index.update(key, priority: priority)
            reference[key] = priority
            let expected = reference.min { ($0.value, $0.key) < ($1.value, $1.key) }
            #expect(index.oldest == expected?.key)
        }
        while let key = index.oldest {
            reference[key] = nil
            index.update(key, priority: nil)
            #expect(index.oldest == reference.min { ($0.value, $0.key) < ($1.value, $1.key) }?.key)
        }
        #expect(reference.isEmpty)
    }

    @Test func remembersOnlyExplicitCompletedSelectionsAndRespectsOptOut() throws {
        defer { try? FileManager.default.removeItem(at: file) }
        let store = LearningStore(url: file)
        let lexicon = try testLexicon()
        let engine = PinyinEngine(lexicon: lexicon, learning: store)
        let session = Composition(engine: engine)
        session.type("ni")
        #expect(try session.select("拟") == .commit("拟"))
        #expect(store.preferred(for: "ni") == nil)

        engine.learningEnabled = true
        session.type("ni")
        #expect(session.handle(.enter) == .commit("ni"))
        session.type("ni")
        #expect(session.handle(.character(",")) == .commit("你，"))
        #expect(store.preferred(for: "ni") == nil)
        session.type("ni'hao")
        #expect(try session.select("拟") == .refresh)
        #expect(store.preferred(for: "ni'hao") == nil)
        #expect(try session.select("号") == .commit("拟号"))
        #expect(store.preferred(for: "ni'hao") == "拟号")
        #expect(store.preferred(for: "hao") == nil)
        store.flush()

        let restored = PinyinEngine(lexicon: lexicon, learning: LearningStore(url: file))
        #expect(restored.convert("ni'hao").candidates.first?.text == "你好")
        restored.learningEnabled = true
        #expect(restored.convert("ni'hao").candidates.first == Candidate("拟号", consumed: 6))
        restored.learningEnabled = false
        #expect(restored.convert("ni'hao").candidates.first?.text == "你好")
    }

    @Test func equallyFrequentChoicesFavorTheLatestAndIgnoreRawText() {
        defer { try? FileManager.default.removeItem(at: file) }
        let store = LearningStore(url: file)
        store.record(input: "ni", text: "泥")
        store.record(input: "ni", text: "妮")
        store.record(input: "hao", text: "hao")
        store.flush()
        let restored = LearningStore(url: file)
        #expect(restored.preferred(for: "ni") == "妮")
        #expect(restored.ranked(for: "ni") == ["妮", "泥"])
        #expect(restored.preferred(for: "hao") == nil)
    }

    @Test func secondCorrectionForTheSameSpellingWinsAcrossRestartAndUnrelatedInput() {
        defer { try? FileManager.default.removeItem(at: file) }
        let store = LearningStore(url: file)
        for _ in 0..<20 { store.record(input: "ni", text: "泥") }
        store.record(input: "ni", text: "拟")
        #expect(store.ranked(for: "ni") == ["泥", "拟"])
        store.flush()
        let restored = LearningStore(url: file)
        #expect(restored.ranked(for: "ni") == ["泥", "拟"])
        restored.record(input: "hao", text: "好")
        restored.record(input: "ni", text: "拟")
        #expect(restored.ranked(for: "ni") == ["拟", "泥"])
        restored.flush()
        #expect(LearningStore(url: file).ranked(for: "ni") == ["拟", "泥"])
    }

    @Test func unrelatedExceptionsDoNotCombineIntoAChangeOfPreference() {
        let store = LearningStore(url: file)
        defer { store.clear() }
        for _ in 0..<20 { store.record(input: "ni", text: "你") }
        store.record(input: "ni", text: "妮")
        store.record(input: "ni", text: "泥")
        #expect(store.ranked(for: "ni") == ["你", "泥", "妮"])
        store.record(input: "ni", text: "你")
        store.record(input: "ni", text: "泥")
        #expect(store.preferred(for: "ni") == "你")
    }

    @Test func immediateReversalSurvivesRestartWithoutLockingThePreference() throws {
        defer { try? FileManager.default.removeItem(at: file) }
        // Version 7 saved one change of mind without any transition field.
        let history = Data("""
            {"ni":{"text":"你","order":9,"weight":2.99,
                   "alternatives":[{"text":"拟","weight":1}],"lastAlternative":0}}
            """.utf8)
        try history.write(to: file)
        let old = LearningStore(url: file)
        old.record(input: "ni", text: "拟")
        #expect(old.ranked(for: "ni") == ["拟", "你"])
        old.flush()

        let reopened = LearningStore(url: file)
        reopened.record(input: "hao", text: "好")
        reopened.record(input: "ni", text: "你")
        #expect(reopened.preferred(for: "ni") == "你")
        reopened.flush()

        let restored = LearningStore(url: file)
        for _ in 0..<20 { restored.record(input: "ni", text: "你") }
        for _ in 0..<2 { restored.record(input: "ni", text: "拟") }
        #expect(restored.ranked(for: "ni") == ["你", "拟"])
        restored.record(input: "ni", text: "拟")
        #expect(restored.ranked(for: "ni") == ["拟", "你"])
        for _ in 0..<20 { restored.record(input: "ni", text: "拟") }
        for _ in 0..<2 { restored.record(input: "ni", text: "你") }
        #expect(restored.preferred(for: "ni") == "你")
        restored.clear()
    }

    @Test func reversalRequiresTheDisplacedWordAndExpiresWithItsEvidence() {
        let store = LearningStore(url: file)
        defer { store.clear() }
        for next in ["拟", "妮", "你"] {
            store.clear()
            for _ in 0..<20 { store.record(input: "ni", text: "你") }
            for _ in 0..<2 { store.record(input: "ni", text: "拟") }
            store.record(input: "ni", text: next)
            if next == "你" {
                for _ in 0..<1_536 { store.record(input: "hao", text: "好") }
            }
            for _ in 0..<20 { store.record(input: "ni", text: next) }
            for _ in 0..<2 { store.record(input: "ni", text: "泥") }
            #expect(store.preferred(for: "ni") == "泥")
        }
    }

    @Test func preferenceReplayScoresBeforeRecordingEachChoice() {
        let store = LearningStore(url: file)
        defer { store.clear() }
        func replay(_ select: (Int) -> Bool) -> Int {
            store.clear()
            var hits = 0
            for i in 0..<1_000 {
                let word = select(i) ? "拟" : "你"
                if store.preferred(for: "ni") == word { hits += 1 }
                store.record(input: "ni", text: word)
            }
            return hits
        }
        // One cold start and 100 isolated exceptions.
        #expect(replay { $0 % 10 == 5 } == 899)
        // The first pair looks like a real switch until the user reverts it.
        #expect(replay { (5...6).contains($0 % 20) } == 898)
        // One cold start and at most two misses on each of 19 switches.
        #expect(replay { ($0 / 50).isMultiple(of: 2) } >= 961)
    }

    @Test func missingOrInvalidMetadataDoesNotPromoteAnOlderAlternative() throws {
        let data = Data("""
            {"ni":{"text":"你","order":5,"weight":4,"alternatives":[{"text":"拟","weight":1}]},
             "hao":{"text":"好","order":6,"weight":4,"alternatives":[{"text":"号","weight":1}],
                    "lastAlternative":99,"transition":99}}
            """.utf8)
        try data.write(to: file)
        let store = LearningStore(url: file)
        defer { store.clear() }
        store.record(input: "ni", text: "拟")
        store.record(input: "hao", text: "号")
        #expect(store.ranked(for: "ni") == ["你", "拟"])
        #expect(store.ranked(for: "hao") == ["好", "号"])
    }

    @Test func learnedAlternativesStayNearTheHeadWithoutDisplacingAnExplicitShortcut() throws {
        defer { try? FileManager.default.removeItem(at: file) }
        let store = LearningStore(url: file)
        defer { store.flush() }
        let engine = PinyinEngine(lexicon: try testLexicon(), learning: store)
        let session = Composition(engine: engine)
        engine.learningEnabled = true
        for word in ["尼", "尼", "妮", "泥"] {
            session.type("ni")
            #expect(try session.select(word) == .commit(word))
        }
        let words = engine.convert("ni").candidates.map(\.text)
        #expect(words.prefix(4) == ["尼", "你", "泥", "妮"])
        #expect(Set(words).count == words.count)
        engine.personal = PersonalDictionary([("ni", "自定义")])
        #expect(engine.convert("ni").candidates.first == Candidate("自定义", consumed: 2))
        engine.personal = PersonalDictionary()
        #expect(engine.convert("ni").candidates.first?.text == "尼")
        engine.learningEnabled = false
        #expect(engine.convert("ni").candidates.first?.text == "你")
        #expect(LearningStore(url: file).ranked(for: "ni") == ["尼", "泥", "妮"])
        engine.learningEnabled = true
        #expect(engine.convert("ni").candidates.map(\.text) == words)
    }

    @Test func rapidToggleFlushesEachConfirmationAndPendingWorkCannotUndoClear() async throws {
        defer { try? FileManager.default.removeItem(at: file) }
        let store = LearningStore(url: file)
        for _ in 0..<3 {
            store.setActive(true)
            store.record(input: "ni", text: "妮")
            store.setActive(false)
            store.record(input: "ni", text: "拟")
        }
        store.setActive(true)
        store.record(input: "ni", text: "泥")
        #expect(store.ranked(for: "ni") == ["妮", "泥"])
        store.clear()
        store.record(input: "hao", text: "好")
        store.setActive(false)
        try await Task.sleep(for: .milliseconds(650))
        let restored = LearningStore(url: file)
        #expect(restored.ranked(for: "ni").isEmpty)
        #expect(restored.ranked(for: "hao") == ["好"])
    }

    @Test func rankingAgesByConfirmedSelectionsOnlyAndKeepsDistinctChoicesBounded() {
        defer { try? FileManager.default.removeItem(at: file) }
        let store = LearningStore(url: file)
        defer { store.flush() }
        for word in ["尼", "你", "妮", "泥", "拟"] { store.record(input: "ni", text: word) }
        #expect(store.ranked(for: "ni") == ["拟", "泥", "妮", "你"])
        for _ in 0..<4 { store.record(input: "ni", text: "拟") }
        for _ in 0..<1_536 {
            _ = store.preferred(for: "ni")
            store.record(input: "hao", text: "hao")
        }
        store.record(input: "ni", text: "泥")
        #expect(store.preferred(for: "ni") == "拟")
        for _ in 0..<1_536 { store.record(input: "hao", text: "好") }
        store.record(input: "ni", text: "妮")
        #expect(store.ranked(for: "ni").prefix(2) == ["妮", "拟"])
    }

    @Test func oldFilesLoadWithoutRewritingAndRemainReadableAfterUpdates() throws {
        defer { try? FileManager.default.removeItem(at: file) }
        let legacy = Data(#"{"ni":{"text":"泥","order":5},"ni'hao":{"text":"拟号","order":6}}"#.utf8)
        try legacy.write(to: file)
        let store = LearningStore(url: file)
        #expect(store.preferred(for: "ni") == "泥")
        #expect(store.preferred(for: "ni'hao") == "拟号")
        store.flush()
        #expect(try Data(contentsOf: file) == legacy)
        store.record(input: "ni", text: "妮")
        store.flush()
        struct Legacy: Decodable {
            var text: String
            var order: UInt64
        }
        let decoded = try JSONDecoder().decode([String: Legacy].self, from: Data(contentsOf: file))
        #expect(decoded["ni"]?.text == "妮")
        #expect(decoded["ni"]?.order == 7)
        #expect(decoded["ni'hao"]?.text == "拟号")
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(attrs[.posixPermissions] as? Int == 0o600)
    }

    @Test func disablingDrainsConfirmedEditsAndStopsReadingOrRecordingUntilReenabled() throws {
        defer { try? FileManager.default.removeItem(at: file) }
        let store = LearningStore(url: file)
        store.record(input: "ni", text: "拟")
        store.setActive(false)
        let saved = try Data(contentsOf: file)
        store.record(input: "ni", text: "泥")
        #expect(store.ranked(for: "ni").isEmpty)
        store.flush()
        #expect(try Data(contentsOf: file) == saved)
        store.setActive(true)
        #expect(store.ranked(for: "ni") == ["拟"])
        store.setActive(false)
        store.clear()
        store.setActive(true)
        #expect(store.ranked(for: "ni").isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func invalidHistoryDoesNotCorruptOtherSpellingsOrOverflowTheClock() throws {
        defer { try? FileManager.default.removeItem(at: file) }
        let invalid = Data("""
            {"ni":{"text":"拟","order":18446744073709551615},
             "shi":{"text":"诗","order":4,"weight":3,"alternatives":[{"text":"诗","weight":2}]},
             "hao":{"text":"号","order":1}}
            """.utf8)
        try invalid.write(to: file)
        let store = LearningStore(url: file)
        defer { store.flush() }
        #expect(store.preferred(for: "ni") == nil)
        #expect(store.preferred(for: "shi") == nil)
        #expect(store.preferred(for: "hao") == "号")
        store.record(input: "ni", text: "泥")
        #expect(store.preferred(for: "ni") == "泥")
    }

    @Test func clearingAfterFlushCannotReplayDelayedWrite() async throws {
        defer { try? FileManager.default.removeItem(at: file) }
        let store = LearningStore(url: file)
        store.record(input: "ni", text: "拟")
        store.flush()
        #expect(LearningStore(url: file).preferred(for: "ni") == "拟")
        store.clear()
        store.flush()
        #expect(store.preferred(for: "ni") == nil)
        // Cross the debounce deadline of the *original* pending work item.
        try await Task.sleep(for: .milliseconds(600))
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(LearningStore(url: file).preferred(for: "ni") == nil)
    }

    @Test func clearingBeforeFlushCancelsPendingRecord() async throws {
        defer { try? FileManager.default.removeItem(at: file) }
        let store = LearningStore(url: file)
        store.record(input: "ni", text: "泥")
        store.clear()
        store.flush()
        try await Task.sleep(for: .milliseconds(600))
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}
