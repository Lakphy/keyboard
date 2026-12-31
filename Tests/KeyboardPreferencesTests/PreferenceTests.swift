import Foundation
import Testing
@testable import KeyboardPreferences

struct PhraseFileTests {
    @Test func normalizesSpelling() throws {
        let item = try UserPhrase(code: "  LÜ’SE  de ", text: "  绿色的  ")
        #expect(item.code == "lv se de")
        #expect(item.text == "绿色的")
        #expect(item.compactCode == "lvsede")
        #expect(throws: PhraseError.invalidCode) { try UserPhrase(code: "zh1", text: "中") }
        #expect(throws: PhraseError.invalidCode) { try UserPhrase(code: "'", text: "引号") }
        #expect(throws: PhraseError.invalidCode) { try UserPhrase(code: String(repeating: "a", count: 65), text: "啊") }
        #expect(throws: PhraseError.invalidText) { try UserPhrase(code: "a", text: " \t") }
        #expect(throws: PhraseError.invalidText) { try UserPhrase(code: "a", text: "啊\n啊") }
    }

    @Test func tsvRoundTrip() throws {
        let data = Data("\u{FEFF}# 备注\r\n\r\nqing ping\t青苹\r\nmac\tMac\r\nSwiftUI\tsui fu\t100\r\n".utf8)
        let (entries, report) = try PhraseFile.merge(data, into: [])
        #expect(entries.map(\.text) == ["青苹", "Mac", "SwiftUI"])
        #expect(report.added == 3)
        #expect(report.invalid == 0)
        let (roundTrip, _) = try PhraseFile.merge(PhraseFile.export(entries), into: [])
        #expect(roundTrip == entries)
    }

    @Test func rimeMetadataAndInvalidRows() throws {
        let data = Data("""
        ---
        name: user
        ...
        Apple\tpg
        青苹\tqing ping\t99.2%
        青苹\tqing'ping
        缺少拼音
        无效\twu xiao\tbad
        词库\tci ku\t12
        """.utf8)
        let existing = try UserPhrase(code: "ci ku", text: "词库")
        let (entries, report) = try PhraseFile.merge(data, into: [existing])
        #expect(entries.map(\.text) == ["词库", "Apple", "青苹"])
        #expect(report.added == 2)
        #expect(report.duplicates == 2)
        #expect(report.invalid == 2)
        #expect(report.firstInvalidLine == 7)
    }

    @Test func rejectsUnreadableImports() {
        #expect(throws: PhraseError.encoding) { try PhraseFile.merge(Data([0xff]), into: []) }
        #expect(throws: PhraseError.noEntries) { try PhraseFile.merge(Data("无效行".utf8), into: []) }
    }
}

@MainActor
struct PreferenceStoreTests {
    let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)

    @Test func automaticAndFixedSizingPersistTogether() {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PreferenceStore(directory: directory)
        #expect(store.automaticSizing)
        #expect(store.fixedPageSize == nil)
        var changes = 0
        store.onChange = { changes += 1 }
        store.fixedPageSize = 8
        #expect(changes == 1)
        #expect(!store.automaticSizing)
        #expect(PreferenceStore(directory: directory).fixedPageSize == 8)
        store.fixedPageSize = nil
        #expect(changes == 2)
        let restored = PreferenceStore(directory: directory)
        #expect(restored.automaticSizing)
        #expect(restored.pageSize == 8)
        restored.automaticSizing = false
        #expect(restored.fixedPageSize == 8)
        restored.pageSize = 7
        #expect(PreferenceStore(directory: directory).fixedPageSize == 7)
    }

    @Test(arguments: [5, 6, 7, 8, 9])
    func legacySizingKeepsCustomLimits(_ count: Int) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let json = """
        {"pageSize":\(count),"learningEnabled":true,"chinesePunctuation":false}
        """
        try Data(json.utf8).write(to: directory.appending(path: "preferences.json"))
        let store = PreferenceStore(directory: directory)
        #expect(store.errorMessage == nil)
        #expect(store.pageSize == count)
        #expect(store.automaticSizing == (count == 7))
        #expect(store.learningEnabled)
        #expect(!store.chinesePunctuation)
        store.learningEnabled = false
        #expect(PreferenceStore(directory: directory).automaticSizing == (count == 7))
    }

    @Test func optionsPersistOnlyAfterChanges() {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PreferenceStore(directory: directory)
        #expect(store.pageSize == 7)
        #expect(store.chinesePunctuation)
        #expect(store.learningEnabled)
        var changes = 0
        store.onChange = { changes += 1 }
        store.pageSize = 4
        #expect(store.pageSize == 5)
        store.pageSize = 20
        store.pageSize = 9
        store.learningEnabled = false
        store.chinesePunctuation = false
        #expect(changes == 4)
        let restored = PreferenceStore(directory: directory)
        #expect(restored.pageSize == 9)
        #expect(!restored.chinesePunctuation)
        #expect(!restored.learningEnabled)
    }

    @Test func newInstallEnablesLocalFeaturesAndRespectsSavedOptOuts() {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PreferenceStore(directory: directory)
        #expect(store.automaticSizing && store.chinesePunctuation && store.correctionEnabled)
        #expect(store.showPredictions && store.localQwenEnabled && !store.qwenAvailable)
        #expect(store.learningEnabled && store.persistTopics && store.enhancedLearning && store.separateScenarios)
        #expect(store.diagnosticsEnabled && store.captureChoices)
        #expect(!store.canEnableAllLocalFeatures)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        store.localQwenEnabled = false
        store.persistTopics = false
        store.enhancedLearning = false
        store.learningEnabled = false
        store.diagnosticsEnabled = false
        let restored = PreferenceStore(directory: directory)
        #expect(!restored.localQwenEnabled && restored.showPredictions)
        #expect(!restored.learningEnabled && !restored.persistTopics)
        #expect(!restored.enhancedLearning && !restored.separateScenarios)
        #expect(!restored.diagnosticsEnabled && !restored.captureChoices)
    }

    @Test func enableAllPublishesOneCompleteSnapshotWithoutResettingTypingPreferences() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "preferences.json")
        let legacy = Data("""
        {"pageSize":6,"chinesePunctuation":false,"correctionEnabled":false,
         "showPredictions":false,"learningEnabled":false,"diagnosticsEnabled":false}
        """.utf8)
        try legacy.write(to: file)
        let store = PreferenceStore(directory: directory)
        #expect(store.canEnableAllLocalFeatures && !store.learningEnabled && !store.captureChoices)
        #expect(try Data(contentsOf: file) == legacy)
        var changes = 0
        store.onChange = { [directory] in
            changes += 1
            let saved = PreferenceStore(directory: directory)
            #expect(saved.errorMessage == nil && saved.fixedPageSize == 6)
            #expect(!saved.chinesePunctuation && !saved.correctionEnabled)
            #expect(saved.showPredictions && saved.localQwenEnabled && !saved.qwenAvailable)
            #expect(saved.learningEnabled && saved.persistTopics && saved.enhancedLearning && saved.separateScenarios)
            #expect(saved.diagnosticsEnabled && saved.captureChoices)
        }
        store.enableAllLocalFeatures()
        #expect(!store.canEnableAllLocalFeatures && store.errorMessage == nil)
        store.enableAllLocalFeatures()
        #expect(changes == 1)
    }

    @Test func failedBulkEnableLeavesAllOptOutsInEffect() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PreferenceStore(directory: directory)
        store.showPredictions = false
        store.localQwenEnabled = false
        store.learningEnabled = false
        store.diagnosticsEnabled = false
        try FileManager.default.removeItem(at: directory)
        try Data().write(to: directory)
        var changes = 0
        store.onChange = { changes += 1 }
        store.enableAllLocalFeatures()
        #expect(changes == 0 && store.errorMessage != nil && store.canEnableAllLocalFeatures)
        #expect(!store.showPredictions && !store.localQwenEnabled && !store.learningEnabled)
        #expect(!store.diagnosticsEnabled && !store.captureChoices)
    }

    @Test func previewChangesStayInMemoryWithoutPersonalData() async throws {
        let trial = PreferenceStore.preview()
        #expect(!trial.canEnableAllLocalFeatures)
        trial.enableAllLocalFeatures()
        var changes = 0
        trial.onChange = { changes += 1 }
        trial.chinesePunctuation = false
        trial.learningEnabled = true
        trial.persistTopics = true
        trial.enhancedLearning = true
        trial.separateScenarios = true
        trial.diagnosticsEnabled = true
        trial.captureChoices = true
        trial.localQwenEnabled = true
        #expect(!trial.chinesePunctuation && PreferenceStore.preview().chinesePunctuation)
        #expect(changes == 1 && trial.errorMessage == nil)
        #expect(!trial.learningEnabled && !trial.persistTopics)
        #expect(!trial.enhancedLearning && !trial.separateScenarios)
        #expect(!trial.diagnosticsEnabled && !trial.captureChoices && !trial.localQwenEnabled)
        let phrase = try UserPhrase(code: "qp", text: "青苹")
        await #expect(throws: PhraseError.unavailable) { try await trial.save(phrase, replacing: nil) }
        #expect(trial.phrases.isEmpty)
    }

    @Test func mutationAndImport() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PreferenceStore(directory: directory)
        let item = try UserPhrase(code: "qp", text: "青苹")
        let updated = try UserPhrase(code: "qing ping", text: "青苹")
        var changes = 0
        store.onChange = { changes += 1 }
        try await store.save(item, replacing: nil)
        await #expect(throws: PhraseError.duplicate) { try await store.save(item, replacing: nil) }
        try await store.save(updated, replacing: item)
        let source = directory.appending(path: "sample.tsv")
        try PhraseFile.export([item, updated]).write(to: source)
        let report = try await store.importFile(source)
        #expect(report.added == 1)
        #expect(report.duplicates == 1)
        #expect(store.phrases == [updated, item])
        try await store.remove([updated])
        #expect(PreferenceStore(directory: directory).phrases == [item])
        #expect(changes == 4)
    }

    @Test func onlyAnExplicitAdditionRestoresADeletedCandidate() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PreferenceStore(directory: directory)
        let first = try UserPhrase(code: "qp", text: "青苹")
        let second = try UserPhrase(code: "qing ping", text: "青苹")
        let longer = try UserPhrase(code: "qpg", text: "青苹果")
        var restored: [String] = []
        store.onPhraseAdded = { restored.append($0) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = directory.appending(path: "sample.tsv")
        try PhraseFile.export([first, second, longer]).write(to: source)
        _ = try await store.importFile(source)
        try store.removePhrases(matching: first.text)
        #expect(PreferenceStore(directory: directory).phrases == [longer])
        _ = try await store.importFile(source)
        #expect(restored.isEmpty)
        try store.removePhrases(matching: first.text)
        try await store.save(first, replacing: nil)
        #expect(restored == ["青苹"])
    }

    @Test func protectsUnreadableDictionary() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = directory.appending(path: "phrases.json")
        let bytes = Data("damaged".utf8)
        try bytes.write(to: source)
        let store = PreferenceStore(directory: directory)
        #expect(store.errorMessage != nil)
        #expect(!store.canEditCandidates)
        #expect(throws: PhraseError.unavailable) { try store.removePhrases(matching: "青苹") }
        let item = try UserPhrase(code: "qp", text: "青苹")
        await #expect(throws: PhraseError.unavailable) { try await store.save(item, replacing: nil) }
        #expect(try Data(contentsOf: source) == bytes)
        #expect(store.phrases.isEmpty)
    }

    @Test func failedWritesDoNotPublishChanges() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PreferenceStore(directory: directory)
        var changes = 0
        store.onChange = { changes += 1 }
        // A regular file blocks creation of the preferences directory.
        try Data().write(to: directory)
        store.pageSize = 8
        #expect(store.pageSize == 7)
        #expect(store.errorMessage != nil)
        let phrase = try UserPhrase(code: "qp", text: "青苹")
        await #expect(throws: (any Error).self) { try await store.save(phrase, replacing: nil) }
        #expect(!store.isUpdating)
        #expect(store.phrases.isEmpty)
        #expect(changes == 0)
    }
}
