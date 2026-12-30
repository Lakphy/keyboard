import Foundation
import Testing
import KeyboardPreferences

@MainActor
struct CorrectionPreferenceTests {
    private let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    private var file: URL { directory.appending(path: "preferences.json") }

    @Test func correctionDefaultsOnAndPublishesOnlyChanges() {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PreferenceStore(directory: directory)
        #expect(store.correctionEnabled)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        var published = [Bool]()
        store.onChange = { [weak store] in
            if let store { published.append(store.correctionEnabled) }
        }
        store.correctionEnabled = false
        store.correctionEnabled = false
        #expect(!PreferenceStore(directory: directory).correctionEnabled)
        store.correctionEnabled = true
        #expect(PreferenceStore(directory: directory).correctionEnabled)
        #expect(published == [false, true])
    }

    @Test func legacyOptionsKeepTheirValuesWhenCorrectionIsDisabled() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacy = Data("""
        {"pageSize":8,"automaticSizing":false,"chinesePunctuation":false,"showPredictions":false,
         "learningEnabled":true,"diagnosticsEnabled":true,"captureChoices":true}
        """.utf8)
        try legacy.write(to: file)
        let store = PreferenceStore(directory: directory)
        #expect(store.correctionEnabled)
        #expect(try Data(contentsOf: file) == legacy)
        store.correctionEnabled = false
        let restored = PreferenceStore(directory: directory)
        #expect(!restored.correctionEnabled)
        #expect(!restored.automaticSizing && restored.pageSize == 8)
        #expect(!restored.chinesePunctuation && !restored.showPredictions)
        #expect(restored.learningEnabled && restored.diagnosticsEnabled && restored.captureChoices)
    }
}
