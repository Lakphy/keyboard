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
        #expect(!store.enhancedLearning && !store.separateScenarios)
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
        #expect(store.localQwenEnabled && !store.qwenAvailable)
        store.learningEnabled = false
        store.localQwenEnabled = false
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
        #expect(store.localQwenEnabled)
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

    @Test func topicPersistenceCanBeRemovedButNotEnabledWhilePaused() {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PreferenceStore(directory: directory)
        store.persistTopics = false
        store.learningEnabled = false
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

    @Test func turningOffEnhancedLearningRequiresReenablingScenariosSeparately() {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PreferenceStore(directory: directory)
        store.enhancedLearning = false
        store.persistTopics = false
        store.learningEnabled = false
        store.enhancedLearning = true
        store.separateScenarios = true
        #expect(!store.enhancedLearning && !store.separateScenarios)
        store.learningEnabled = true
        store.separateScenarios = true
        store.enhancedLearning = true
        #expect(!store.separateScenarios && !store.persistTopics)
        store.separateScenarios = true
        store.learningEnabled = false
        let paused = PreferenceStore(directory: directory)
        #expect(!paused.learningEnabled && paused.enhancedLearning && paused.separateScenarios)
        paused.separateScenarios = false
        paused.separateScenarios = true
        #expect(!paused.separateScenarios)
        paused.learningEnabled = true
        paused.separateScenarios = true
        var changes = 0
        paused.onChange = { changes += 1 }
        paused.enhancedLearning = false
        #expect(changes == 1 && !paused.separateScenarios)
        paused.enhancedLearning = true
        #expect(!PreferenceStore(directory: directory).separateScenarios)
    }

    @Test func enhancedLearningFailsClosedOnWriteErrors() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PreferenceStore(directory: directory)
        #expect(store.learningEnabled && store.enhancedLearning && store.separateScenarios)
        try Data().write(to: directory)
        var changes = 0
        store.onChange = { changes += 1 }
        store.separateScenarios = false
        store.separateScenarios = true
        #expect(!store.separateScenarios && changes == 1)
        store.enhancedLearning = false
        store.enhancedLearning = true
        #expect(!store.enhancedLearning && changes == 2)
    }

    @Test func malformedScenarioGrantCannotBeReactivatedByEnablingLearning() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("""
        {"pageSize":7,"chinesePunctuation":true,"learningEnabled":true,"separateScenarios":true}
        """.utf8).write(to: directory.appending(path: "preferences.json"))
        let store = PreferenceStore(directory: directory)
        store.enhancedLearning = true
        #expect(!store.separateScenarios)
    }
}
