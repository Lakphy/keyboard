import Foundation
import Testing
@testable import KeyboardPreferences

@MainActor
struct DiagnosticsPreferenceTests {
    private let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    private var file: URL { directory.appending(path: "preferences.json") }

    @Test func oldPreferencesEnableCountsButNeverText() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fresh = PreferenceStore(directory: directory)
        #expect(fresh.diagnosticsEnabled && fresh.captureChoices)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacy = Data("""
        {"pageSize":8,"chinesePunctuation":false,"learningEnabled":true,"showPredictions":false}
        """.utf8)
        try legacy.write(to: file)
        let store = PreferenceStore(directory: directory)
        #expect(store.diagnosticsEnabled && !store.captureChoices)
        #expect(try Data(contentsOf: file) == legacy)
        store.diagnosticsEnabled = false
        let restored = PreferenceStore(directory: directory)
        #expect(!restored.diagnosticsEnabled && !restored.captureChoices)
        #expect(restored.learningEnabled && !restored.showPredictions)
        #expect(restored.pageSize == 8 && !restored.chinesePunctuation)
    }

    @Test func captureRequiresSeparateOptInAfterReenable() {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PreferenceStore(directory: directory)
        var published = [[Bool]]()
        store.onChange = { [weak store] in
            guard let store else { return }
            published.append([store.diagnosticsEnabled, store.captureChoices])
        }
        store.captureChoices = true
        #expect(PreferenceStore(directory: directory).captureChoices)
        store.captureChoices = true
        store.diagnosticsEnabled = false
        store.captureChoices = true
        #expect(!PreferenceStore(directory: directory).captureChoices)
        store.diagnosticsEnabled = true
        #expect(!store.captureChoices && store.learningEnabled)
        store.captureChoices = true
        #expect(PreferenceStore(directory: directory).captureChoices)
        #expect(published == [[false, false], [true, false], [true, true]])
    }

    @Test func parentSwitchWinsWhenStoredValuesDisagree() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("""
        {"pageSize":7,"chinesePunctuation":true,"learningEnabled":false,"diagnosticsEnabled":false,"captureChoices":true}
        """.utf8).write(to: file)
        let store = PreferenceStore(directory: directory)
        #expect(store.errorMessage == nil)
        #expect(!store.diagnosticsEnabled && !store.captureChoices)
        store.diagnosticsEnabled = true
        #expect(!PreferenceStore(directory: directory).captureChoices)
    }

    @Test func corruptedPreferencesDisablePersonalDataUseAndRemainIntact() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let damaged = Data("""
        {"pageSize":7,"chinesePunctuation":true,"learningEnabled":true,"diagnosticsEnabled":null,"captureChoices":true}
        """.utf8)
        try damaged.write(to: file)
        let store = PreferenceStore(directory: directory)
        #expect(store.errorMessage != nil)
        #expect(!store.localQwenEnabled && !store.learningEnabled)
        #expect(!store.persistTopics && !store.enhancedLearning && !store.separateScenarios)
        store.learningEnabled = true
        store.localQwenEnabled = true
        store.diagnosticsEnabled = true
        store.captureChoices = true
        #expect(!store.localQwenEnabled && !store.learningEnabled)
        #expect(!store.diagnosticsEnabled && !store.captureChoices)
        #expect(try Data(contentsOf: file) == damaged)
    }

    @Test func failedWriteCanStopButNeverStartCapture() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PreferenceStore(directory: directory)
        #expect(store.captureChoices)
        try Data().write(to: directory)
        var changes = 0
        store.onChange = { changes += 1 }
        store.captureChoices = false
        #expect(store.errorMessage != nil)
        #expect(store.diagnosticsEnabled && !store.captureChoices)
        store.captureChoices = true
        #expect(!store.captureChoices)
        store.diagnosticsEnabled = false
        store.diagnosticsEnabled = true
        #expect(!store.diagnosticsEnabled && !store.captureChoices)
        #expect(changes == 2)
    }
}
