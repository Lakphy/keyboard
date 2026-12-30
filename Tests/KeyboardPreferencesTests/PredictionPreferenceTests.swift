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
        store.showPredictions = false
        let restored = PreferenceStore(directory: directory)
        #expect(!restored.showPredictions)
        #expect(restored.learningEnabled)
        #expect(!restored.chinesePunctuation)
        #expect(!restored.automaticSizing)
        #expect(restored.pageSize == 8)
    }
}
