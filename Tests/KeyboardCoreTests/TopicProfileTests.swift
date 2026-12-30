import CryptoKit
import Foundation
import KeyboardCore
@testable import KeyboardPinyin
import Testing

struct TopicProfileTests {
    private let folder = URL(filePath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Data/Language")
    private let travel = "坐飞机出差旅行要提前购买机票去"
    private let design = "帮忙修改电脑桌面壁纸更换新的图片"

    private final class Store {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        var url: URL { directory.appending(path: "preferences.json") }
        var day = 2_000
        var exists: Bool { FileManager.default.fileExists(atPath: url.path) }
        init() throws { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: directory) }
        func open(_ model: ContextModel? = nil) -> OnlineAdaptation {
            OnlineAdaptation(url: url, model: model, today: { self.day })
        }
        func snapshot() throws -> TopicProfiles.Snapshot {
            try JSONDecoder().decode(TopicProfiles.Snapshot.self, from: Data(contentsOf: url))
        }
    }

    private func row(_ memory: OnlineAdaptation, _ context: String, _ model: ContextModel? = nil) -> [String] {
        var words = ["背景", "北京", "笔记"]
        memory.rerank(&words, after: context, model: model)
        return words
    }

    @Test func archivedEvidenceRecoversOneCompleteTailReadingWithoutMovingProtectedSlots() throws {
        let store = try Store()
        let memory = store.open()
        for term in ["北京", "北极"] {
            for _ in 0..<2 { _ = memory.learn(text: term, after: travel) }
        }
        memory.flush()
        let restored = store.open()
        var candidates = ["背景", "编辑", "比较", "笔记", "白酒", "报价", "搬家", "班级", "布局", "北京", "北极"]
            .map { Candidate($0, consumed: 2) }
        candidates[4] = Candidate("补充", consumed: 2, isSupplementary: true)
        candidates[6] = Candidate("半词", consumed: 1)
        let before = candidates
        restored.rerank(&candidates, length: 2, after: design)
        #expect(candidates == before)
        restored.rerank(&candidates, length: 2, after: travel)
        #expect(candidates.prefix(5) == before.prefix(5))
        #expect(candidates[5].text == "北京")
        #expect(candidates[6] == before[6])
        #expect(candidates.last?.text == "北极")
        #expect(candidates.map(\.text).sorted() == before.map(\.text).sorted())
    }

    @Test func relatedEmbeddingsCanBridgeParaphrasesButConflictingCuesVetoTheMatch() {
        var center = [Float](repeating: 0, count: 64)
        let third = 1 / sqrtf(3)
        center[0] = third
        center[16] = third
        center[40] = third
        let cluster = TopicProfiles.Cluster(day: 1, support: 3, features: center)
        var query = center
        query[16] *= 0.84
        query[17] = sqrtf(third * third - query[16] * query[16])
        query[40] *= 0.12
        query[41] = sqrtf(third * third - query[40] * query[40])
        #expect(cluster.similarity(query) > 0.75)
        query = center
        query[1] = third
        query[0] = 0
        #expect(cluster.similarity(query) == 0)
    }

    @Test func digestIndexMatchesPersistedKeysAcrossWordLengthsUndoAndExpiry() throws {
        let store = try Store()
        let model = store.open()
        let words = ["北京", "旅行社", "订票助手", "上海火车站", "国际机场航班"]
        let probes = ["首", "abc", "临时的七个汉字"] + words.reversed() + words
        for word in words {
            for _ in 0..<2 { _ = model.learn(text: word, after: travel) }
        }
        model.flush()
        let snapshot = try store.snapshot()
        let keys = words.map { word in
            Data(SHA256.hash(data: Data((snapshot.salt + word).utf8)).prefix(16)).base64EncodedString()
        }
        #expect(Set(keys) == Set(snapshot.profiles.keys))
        let reopened = store.open()
        let expected = model.topicScores(for: probes, after: travel, model: nil)
        #expect(Set(expected.keys) == Set(words))
        #expect(reopened.topicScores(for: probes, after: travel, model: nil) == expected)
        _ = reopened.learn(text: "回程", after: travel)
        let undo = try #require(reopened.learn(text: "回程", after: travel))
        #expect(!reopened.topicScores(for: ["回程"], after: travel, model: nil).isEmpty)
        undo()
        #expect(reopened.topicScores(for: ["回程"], after: travel, model: nil).isEmpty)
        store.day += 30
        #expect(reopened.topicScores(for: probes, after: travel, model: nil).isEmpty)
        reopened.flush()
    }

    @Test func persistentScoresCanRecoverWordsBeforeTheFinalCut() throws {
        let store = try Store()
        let profile = store.open()
        let words = ["北京", "背景", "北极"]
        _ = profile.learn(text: "北京", after: travel)
        #expect(profile.topicScores(for: words, after: travel, model: nil).isEmpty)
        _ = profile.learn(text: "北京", after: travel)
        profile.flush()
        let reopened = store.open()
        let scores = reopened.topicScores(for: words, after: travel, model: nil)
        #expect(scores.count == 1 && (scores["北京"] ?? 0) > 2)
        #expect(reopened.topicScores(for: words, after: design, model: nil).isEmpty)
        try reopened.clear()
        #expect(reopened.topicScores(for: words, after: travel, model: nil).isEmpty)
    }

    @Test func optInRequiresRepeatedEvidenceAndStoresOnlyWeightedFeatures() throws {
        let model = try ContextModel(directory: folder)
        let store = try Store()
        let memory = store.open(model)
        let stale = memory.learn(text: "北京", after: travel, model: model)
        memory.flush()
        #expect(!store.exists)
        let undo = memory.learn(text: "北京", after: travel, model: model)
        stale?()
        memory.flush()
        let file = try store.snapshot()
        #expect(file.profiles.count == 1 && file.valid)
        #expect(file.profiles.values.first?.first?.support == 2)
        let bytes = try Data(contentsOf: store.url)
        let raw = String(decoding: bytes, as: UTF8.self)
        #expect(!raw.contains("北京") && !raw.contains(travel) && !raw.contains("机票"))
        let attrs = try FileManager.default.attributesOfItem(atPath: store.url.path)
        #expect(attrs[.posixPermissions] as? Int == 0o600)
        let reopened = store.open(model)
        #expect(row(reopened, travel, model).first == "北京")
        #expect(row(reopened, design, model).first == "背景")
        var protected = [Candidate("背景", consumed: 2), Candidate("北京", consumed: 2, isSupplementary: true),
                         Candidate("北京", consumed: 1), Candidate("笔记", consumed: 2)]
        let before = protected
        reopened.rerank(&protected, length: 2, after: travel, model: model)
        #expect(protected == before)
        undo?()
        undo?()
        memory.flush()
        #expect(!store.exists)
        #expect(row(store.open(model), travel, model).first == "背景")
    }

    @Test func sessionTopicsOutliveShortTermWeightsWithoutOpeningAFile() throws {
        let memory = OnlineAdaptation()
        for _ in 0..<2 { _ = memory.learn(text: "北京", after: travel) }
        // The original short-term logistic weights lose two half-lives.
        // The same topic still supplies a conditional preference.
        for _ in 0..<384 { _ = memory.learn(text: "照片", after: design) }
        memory.flush()
        #expect(row(memory, travel).first == "北京")
        #expect(row(memory, design).first == "背景")
        #expect(row(OnlineAdaptation(), travel).first == "背景")
        try memory.clear()
        #expect(row(memory, travel).first == "背景")
    }

    @Test func unrelatedTopicsDoNotCountAsTwoConfirmations() throws {
        let model = try ContextModel(directory: folder)
        let store = try Store()
        let memory = store.open(model)
        for context in [travel, design] {
            _ = memory.learn(text: "北京", after: context, model: model)
        }
        memory.flush()
        #expect(!store.exists)
        for context in [travel, design] {
            _ = memory.learn(text: "北京", after: context, model: model)
        }
        memory.flush()
        let profiles = try store.snapshot().profiles
        #expect(profiles.count == 1 && profiles.values.first?.count == 2)
        #expect(row(store.open(model), travel, model)[0] == "北京")
        #expect(row(store.open(model), design, model)[0] == "北京")
    }

    @Test func expiryAndExplicitClearInvalidatePendingWritesAndUndo() throws {
        let store = try Store()
        let memory = store.open()
        _ = memory.learn(text: "北京", after: travel)
        let receipt = memory.learn(text: "北京", after: travel)
        try memory.clear()
        receipt?()
        memory.flush()
        #expect(!store.exists)
        for _ in 0..<2 { _ = memory.learn(text: "北京", after: travel) }
        memory.flush()
        let firstSalt = try store.snapshot().salt
        #expect(row(store.open(), travel).first == "北京")
        store.day += 30
        let expired = store.open()
        #expect(row(expired, travel).first == "背景")
        expired.flush()
        #expect(!store.exists)
        try expired.clear()
        for _ in 0..<2 { _ = expired.learn(text: "北京", after: travel) }
        expired.flush()
        #expect(try store.snapshot().salt != firstSalt)
        try OnlineAdaptation.remove(at: store.url)
        #expect(!store.exists)
    }

    @Test func lifetimeModelIdentityAndUnsupportedSchemas() throws {
        let model = try ContextModel(directory: folder)
        let store = try Store()
        let previous = store.open()
        for _ in 0..<2 { _ = previous.learn(text: "北京", after: travel) }
        previous.flush()
        let changed = store.open(model)
        #expect(row(changed, travel, model).first == "背景")
        #expect(!store.exists)
        for _ in 0..<2 { _ = changed.learn(text: "北京", after: travel, model: model) }
        changed.flush()
        let data = try Data(contentsOf: store.url)
        let unavailable = store.open()
        for _ in 0..<2 { _ = unavailable.learn(text: "北京", after: design) }
        unavailable.flush()
        #expect(try Data(contentsOf: store.url) == data)
        for invalid in [Data("{}".utf8), Data(#"{"version":42}"#.utf8), Data(repeating: 1, count: 2 * 1024 * 1024 + 1)] {
            try invalid.write(to: store.url)
            let ignored = store.open(model)
            for _ in 0..<2 { _ = ignored.learn(text: "北京", after: travel, model: model) }
            ignored.flush()
            #expect(try Data(contentsOf: store.url) == invalid)
            try ignored.clear()
            #expect(!store.exists)
        }
    }

    @Test func boundedAndNoStoredSurfaceFormAcrossInstallations() throws {
        let a = try Store(), b = try Store()
        for store in [a, b] {
            let memory = store.open()
            for n in 0..<(TopicProfiles.capacity + 5) {
                let term = "词" + String(Unicode.Scalar(0x4e00 + n)!)
                for _ in 0..<2 { _ = memory.learn(text: term, after: travel) }
            }
            memory.flush()
            let before = try store.snapshot()
            #expect(before.profiles.count == TopicProfiles.capacity)
            for n in 0..<20 {
                _ = memory.learn(text: "字" + String(Unicode.Scalar(0x4e00 + n)!), after: travel)
            }
            memory.flush()
            let after = try store.snapshot()
            #expect(Set(before.profiles.keys) == Set(after.profiles.keys))
            #expect(try Data(contentsOf: store.url).count < 2 * 1024 * 1024)
        }
        let first = try a.snapshot()
        let second = try b.snapshot()
        #expect(first.salt != second.salt)
        #expect(Set(first.profiles.keys).isDisjoint(with: second.profiles.keys))
    }

    @Test func interruptedRepeatsCanEnterAFullStoreAndBeUndone() throws {
        let store = try Store()
        let memory = store.open()
        for i in 0..<TopicProfiles.capacity {
            let term = "词" + String(Unicode.Scalar(0x4e00 + i)!)
            for _ in 0..<2 { _ = memory.learn(text: term, after: travel) }
        }
        memory.flush()
        let original = Set(try store.snapshot().profiles.keys)
        _ = memory.learn(text: "北京", after: travel)
        _ = memory.learn(text: "风景", after: design)
        let reverse = memory.learn(text: "北京", after: travel)
        memory.flush()
        #expect(row(store.open(), travel).first == "北京")
        #expect(Set(try store.snapshot().profiles.keys).subtracting(original).count == 1)
        reverse?()
        memory.flush()
        #expect(Set(try store.snapshot().profiles.keys) == original)
        #expect(row(store.open(), travel).first == "背景")
    }

    @Test func vocabularyCountsOnlyDirectConfirmationsAcrossRelaunchAndClear() throws {
        let store = try Store()
        let memory = ContinuationMemory(url: store.url)
        let key = AssociationModel.history("攀岩")
        let common = AssociationModel.history("我们")
        memory.record(after: "周末想去", text: "攀岩")
        memory.record(after: "周末集合", text: "我们")
        let first = memory.familiarWords()
        #expect(first.strength(key) > 0.9 && first.strength(key) <= 1)
        #expect(first.strength(common) == 0)
        #expect(first.keys(length: 2).contains(key))
        #expect(first.keys(length: 3).isEmpty)
        let reverse = memory.learn(after: "计划体验", text: "攀岩", reversible: true)
        #expect(memory.familiarWords().strength(key) > 1.9)
        reverse?()
        #expect(memory.familiarWords().strength(key) <= 1)
        memory.record(after: "大家喜欢", text: "攀岩")
        memory.flush()
        let reopened = ContinuationMemory(url: store.url)
        let after = reopened.familiarWords()
        #expect(after.strength(key) > 1.8 && after.strength(key) <= 2)
        for _ in 0..<1025 { reopened.record(after: "今天", text: "跑步") }
        #expect(reopened.familiarWords().strength(key) == 0)
        reopened.clear()
        #expect(reopened.familiarWords().isEmpty)
    }

    @Test func engineNeedsBothPermissionsAndCanClearWhileDisabled() throws {
        let store = try Store()
        let engine = PinyinEngine(lexicon: try testLexicon("bei jing\t北京\t42000"))
        #expect(engine.loadContextModel(in: folder))
        func learn() {
            for _ in 0..<2 { _ = engine.learnConfirmed(input: nil, text: "北京", after: travel) }
            engine.flushAdaptation()
        }
        try engine.configureAdaptation(file: store.url, persist: true)
        learn()
        #expect(!store.exists)
        try engine.configureAdaptation(file: store.url, persist: false)
        engine.learningEnabled = true
        learn()
        #expect(!store.exists)
        try engine.configureAdaptation(file: store.url, persist: true)
        learn()
        let saved = try Data(contentsOf: store.url)
        engine.learningEnabled = false
        learn()
        #expect(try Data(contentsOf: store.url) == saved)
        try engine.configureAdaptation(file: store.url, persist: false)
        #expect(!store.exists)
        // An old file may remain while an earlier configuration is disabled.
        try saved.write(to: store.url)
        try engine.clearAdaptation()
        #expect(!store.exists)
        try engine.configureAdaptation(file: store.url, persist: true)
        engine.learningEnabled = true
        learn()
        #expect(store.exists)
        try engine.clearAdaptation()
        #expect(!store.exists)
        learn()
        #expect(store.exists)
        engine.learningEnabled = false
        try engine.clearAdaptation()
        #expect(!store.exists)
    }

    @Test func noProfileLocationAndNoPersistenceNeverRequireFileAccess() throws {
        let engine = PinyinEngine(lexicon: try testLexicon("bei jing\t北京\t42000"))
        let store = try Store()
        let sentinel = Data("private".utf8)
        try sentinel.write(to: store.url)
        try engine.clearAdaptation()
        try engine.configureAdaptation(file: store.url, persist: false)
        engine.learningEnabled = true
        for _ in 0..<2 { _ = engine.learnConfirmed(input: nil, text: "北京", after: travel) }
        engine.flushAdaptation()
        #expect(try Data(contentsOf: store.url) == sentinel)
        try engine.clearAdaptation()
        #expect(!store.exists)
    }

    @Test func asynchronousSaveAndClearDoNotResurrectAnOldSnapshot() async throws {
        let store = try Store()
        let memory = store.open()
        for _ in 0..<2 { _ = memory.learn(text: "北京", after: travel) }
        for _ in 0..<100 where !store.exists { try await Task.sleep(for: .milliseconds(20)) }
        #expect(try store.snapshot().profiles.count == 1)
        _ = memory.learn(text: "北京", after: travel)
        try memory.clear()
        try await Task.sleep(for: .milliseconds(700))
        #expect(!store.exists)
    }

    @Test func symbolicLinksCannotReadOrReplaceAnotherStore() throws {
        let store = try Store()
        let other = store.directory.appending(path: "other")
        let sentinel = Data("unchanged".utf8)
        try sentinel.write(to: other)
        try FileManager.default.createSymbolicLink(at: store.url, withDestinationURL: other)
        let memory = store.open()
        for _ in 0..<2 { _ = memory.learn(text: "北京", after: travel) }
        memory.flush()
        #expect(throws: (any Error).self) { try memory.clear() }
        #expect(try Data(contentsOf: other) == sentinel)
    }
}
