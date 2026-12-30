import Foundation
@testable import KeyboardPinyin
import Testing

struct InitialsGrammarTests {
    private let root = URL(filePath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Data/Language")

    private func candidate(_ text: String, _ score: Double, cue: Float = 0) -> InitialsRanker.Entry {
        .init(key: AssociationModel.history(text), score: score,
              prior: 8, lift: 0, link: 0, cue: cue, frequency: 8)
    }

    @Test func writtenContextBreaksTieWhileKeepingRestOfRowStable() throws {
        let index = try InitialsIndex(url: root.appending(path: "initials.kbr"))
        let grammar = try #require(index.grammar)
        let context = "中华人民共和国首都"
        var row = [candidate("备件", 10), candidate("半角", 9.9), candidate("北京", 9.8)]
        let expected = [row[2], row[0], row[1]]
        grammar.promote(&row, after: context, history: AssociationModel.history(context), length: 2)
        #expect(row.map(\.key) == expected.map(\.key))
    }

    @Test func strongLeaderShortHistoryAndOutsideTopFiveAreProtected() throws {
        let grammar = try InitialsGrammar(url: root.appending(path: "domains.kba"))
        let context = "中华人民共和国首都"
        let a = candidate("备件", 10), b = candidate("北京", 9.9)
        let examples = [
            ([a, b], "首都"),
            ([a, b], "中国。首都"),
            ([candidate("备件", 10, cue: 6.5), b], context),
            ([candidate("备件", 15), b], context),
            (Array(repeating: a, count: 5) + [b], context),
            ([a], context),
            ([], context)
        ]
        for (original, prefix) in examples {
            var row = original
            grammar.promote(&row, after: prefix, history: AssociationModel.history(prefix), length: 2)
            #expect(row.map(\.key) == original.map(\.key))
        }
    }

    @Test func reserveCanEnterTheVisibleListButCannotTakeOverTheLeader() throws {
        let grammar = try InitialsGrammar(url: root.appending(path: "domains.kba"))
        #expect(grammar.hasTopics)
        let context = "中华人民共和国首都"
        let terms = ["背景", "编辑", "比较", "毕竟", "笔记", "备件", "半角", "边角", "败家", "北京"]
        let original = terms.map { candidate($0, 10) }
        var row = original
        grammar.refine(&row, after: context, history: AssociationModel.history(context), length: 2)
        #expect(row.count == 9)
        #expect(Set(row.map(\.key)).count == row.count)
        #expect(row.contains { $0.key == AssociationModel.history("北京") })
        #expect(original.prefix(5).contains { $0.key == row.first?.key })

        for short in ["首都", "中华人民共和国。首都"] {
            var protected = original
            grammar.refine(&protected, after: short, history: AssociationModel.history(short), length: 2)
            #expect(protected.map(\.key) == original.prefix(9).map(\.key))
        }
        var strong = original
        strong[0] = candidate("背景", 10, cue: 6.5)
        grammar.refine(&strong, after: context, history: AssociationModel.history(context), length: 2)
        #expect(strong.map(\.key) == original.prefix(9).map(\.key))
    }

    @Test func truncatedExtensionIsRejectedAndLegacyGrammarStillLoads() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let model = try Data(contentsOf: root.appending(path: "domains.kba"), options: .mappedIfSafe)
        // The appended word tables are optional only when using a KBA1 header.
        var prefix = Data(model.prefix(26_335_934))
        try prefix.write(to: file)
        #expect(throws: AssociationModel.Failure.self) { try InitialsGrammar(url: file) }
        prefix[3] = 0x31
        try prefix.write(to: file)
        let legacy = try InitialsGrammar(url: file)
        #expect(!legacy.hasTopics)
    }

    @Test func missingOrTruncatedTablesFailClosed() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(throws: (any Error).self) { try InitialsGrammar(url: file) }
        let valid = try Data(contentsOf: root.appending(path: "domains.kba"), options: .mappedIfSafe)
        for prefix in [valid.prefix(8), valid.prefix(100_000), Data(repeating: 255, count: 16)] {
            try prefix.write(to: file)
            #expect(throws: AssociationModel.Failure.self) { try InitialsGrammar(url: file) }
        }
    }
}
