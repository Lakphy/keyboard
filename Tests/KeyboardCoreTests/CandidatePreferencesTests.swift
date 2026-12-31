import Foundation
import KeyboardCore
@testable import KeyboardPinyin
import Testing

struct CandidatePreferencesTests {
    private let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
    private var url: URL { directory.appending(path: "candidate-preferences.json") }

    @Test func priorityScopesPersistWithoutPlaintextAndDeletionRemovesEveryPenalty() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let policy = CandidatePreferences()
        try policy.open(in: directory)
        try policy.setDemoted(true, text: "攀岩", input: "panyan", after: "上周")
        try policy.setDemoted(true, text: "攀岩", input: nil, after: "下个周末准备")
        try policy.setDemoted(true, text: "散步", input: nil, after: "周末准备")
        let restored = CandidatePreferences()
        try restored.open(in: directory)
        #expect(restored.demotions(input: "panyan", after: "今天")?("攀岩") == true)
        #expect(restored.demotions(input: "py", after: "周末准备") == nil)
        #expect(restored.demotions(input: nil, after: "这个周末准备")?("攀岩") == true)
        #expect(restored.demotions(input: nil, after: "今天准备") == nil)
        let saved = try String(contentsOf: url, encoding: .utf8)
        for value in ["攀岩", "panyan", "周末", "散步"] { #expect(!saved.contains(value)) }
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect(attrs[.posixPermissions] as? Int == 0o600)
        try restored.block("攀岩")
        #expect(restored.isBlocked("攀岩") && !restored.isBlocked("室内攀岩"))
        #expect(restored.demotions(input: "panyan", after: "") == nil)
        #expect(restored.demotions(input: nil, after: "周末准备")?("攀岩") == false)
        #expect(restored.demotions(input: nil, after: "周末准备")?("散步") == true)
        try restored.clearDemotions()
        let again = CandidatePreferences()
        try again.open(in: directory)
        #expect(again.isBlocked("攀岩") && !again.hasDemotions)
        try again.allow("攀岩")
        #expect(!again.isBlocked("攀岩"))
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func rankPenaltyPreservesVisibleSlotsReadingEvidenceAndPartialCandidates() {
        let original = [
            Candidate("世界", consumed: 6, reading: .exact), Candidate("🌍", consumed: 6, isSupplementary: true),
            Candidate("石", consumed: 3), Candidate("师姐", consumed: 6), Candidate("视界", consumed: 6),
            Candidate("时节", consumed: 6), Candidate("事件", consumed: 6)
        ]
        var row = original
        CandidatePriority.lower(&row, in: 0..<6, demoted: { $0 == "世界" }) {
            $0.consumed == 6 && !$0.isSupplementary ? $0.text : nil
        }
        #expect(row.map(\.text) == ["师姐", "🌍", "石", "视界", "世界", "时节", "事件"])
        #expect(row[4].isExactReading)
        var one = ["今天", "👋"]
        CandidatePriority.lower(&one, in: one.indices, demoted: { _ in true }) { $0 }
        #expect(one == ["今天", "👋"])
    }

    @Test func deletingNamedSymbolHeadKeepsAChineseReadingFirstAndDoesNotBlockLongerWords() throws {
        let lexicon = try testLexicon("""
            dui\t对\t900
            dui\t队\t800
            dui hua\t对话\t600
            """)
        let engine = PinyinEngine(lexicon: lexicon)
        try #require(engine.convert("dui").candidates.first?.text == "对")
        try engine.deleteCandidate("对")
        #expect(engine.convert("dui").candidates.first?.text == "队")
        #expect(engine.convert("duihua").candidates.first?.text == "对话")
        #expect(!engine.convert("duihua").candidates.contains { $0.text == "对" })
    }

    @Test func incompatibleAndLinkedFilesDoNotGetOverwrittenByEdits() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let other = directory.appending(path: "other")
        let data = Data(#"{"version":99}"#.utf8)
        try data.write(to: other)
        try files.createSymbolicLink(at: url, withDestinationURL: other)
        let policy = CandidatePreferences()
        #expect(throws: (any Error).self) { try policy.open(in: directory) }
        #expect(throws: (any Error).self) { try policy.block("攀岩") }
        #expect(try Data(contentsOf: other) == data)
        try files.removeItem(at: url)
        try data.write(to: url)
        #expect(throws: (any Error).self) { try policy.open(in: directory) }
        #expect(throws: (any Error).self) { try policy.setDemoted(true, text: "北京", input: "bj", after: "") }
        #expect(try Data(contentsOf: url) == data)
    }
}
