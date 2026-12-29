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
        #expect(!store.learningEnabled)
        var changes = 0
        store.onChange = { changes += 1 }
        store.pageSize = 4
        #expect(store.pageSize == 5)
        store.pageSize = 20
        store.pageSize = 9
        store.learningEnabled = true
        store.chinesePunctuation = false
        #expect(changes == 4)
        let restored = PreferenceStore(directory: directory)
        #expect(restored.pageSize == 9)
        #expect(!restored.chinesePunctuation)
        #expect(restored.learningEnabled)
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

    @Test func protectsUnreadableDictionary() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = directory.appending(path: "phrases.json")
        let bytes = Data("damaged".utf8)
        try bytes.write(to: source)
        let store = PreferenceStore(directory: directory)
        #expect(store.errorMessage != nil)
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
