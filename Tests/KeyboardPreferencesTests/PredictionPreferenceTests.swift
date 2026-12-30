import Foundation
import Testing
import KeyboardPreferences

@MainActor struct PredictionPreferenceTests {
    @Test func oldOptionsRetainCustomizationsAndPredictionsCanBeDisabled() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(PreferenceStore(directory: directory).showPredictions)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let old = """
        {"pageSize":8,"automaticSizing":false,"learningEnabled":true,"chinesePunctuation":false}
        """
        try Data(old.utf8).write(to: directory.appending(path: "preferences.json"))
        let store = PreferenceStore(directory: directory)
        #expect(store.showPredictions)
        #expect(!store.localQwenEnabled)
        #expect(!store.persistTopics)
        store.showPredictions = false
        let restored = PreferenceStore(directory: directory)
        #expect(!restored.showPredictions)
        #expect(restored.learningEnabled)
        #expect(!restored.chinesePunctuation)
        #expect(!restored.automaticSizing)
        #expect(restored.pageSize == 8)
    }

    @Test func assistantIsIndependentAndAvailabilityIsNotPersisted() {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PreferenceStore(directory: directory)
        #expect(!store.localQwenEnabled)
        store.qwenAvailable = true
        #expect(!store.localQwenEnabled)
        store.localQwenEnabled = true
        let loaded = PreferenceStore(directory: directory)
        #expect(loaded.localQwenEnabled && !loaded.qwenAvailable && !loaded.learningEnabled)
        loaded.localQwenEnabled = false
        #expect(!PreferenceStore(directory: directory).localQwenEnabled)
    }

    @Test func stoppingPredictionsOrLocalQwenTakesEffectEvenIfSavingFails() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PreferenceStore(directory: directory)
        store.localQwenEnabled = true
        try FileManager.default.removeItem(at: directory)
        try Data().write(to: directory)
        var changes = 0
        store.onChange = { changes += 1 }
        store.showPredictions = false
        #expect(changes == 1 && !store.showPredictions)
        store.showPredictions = true
        #expect(!store.showPredictions)
        store.localQwenEnabled = false
        #expect(changes == 2 && !store.localQwenEnabled)
        store.localQwenEnabled = true
        #expect(!store.localQwenEnabled && changes == 2)
    }

    @Test func topicPersistenceNeedsSeparateConsentAndCanBeRemovedWhilePaused() {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PreferenceStore(directory: directory)
        store.persistTopics = true
        #expect(!store.persistTopics)
        store.learningEnabled = true
        #expect(!store.persistTopics)
        store.persistTopics = true
        let loaded = PreferenceStore(directory: directory)
        #expect(loaded.persistTopics)
        loaded.learningEnabled = false
        #expect(loaded.persistTopics)
        loaded.persistTopics = false
        #expect(!PreferenceStore(directory: directory).persistTopics)
    }
}
