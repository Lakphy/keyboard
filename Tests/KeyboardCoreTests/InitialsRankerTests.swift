import Foundation
@testable import KeyboardPinyin
import Testing

struct InitialsRankerTests {
    private func entry(_ id: UInt64, _ score: Double, prior: Float = 0,
                       cue: Float = 0) -> InitialsRanker.Entry {
        .init(key: id, score: score, prior: prior, lift: 0, link: 0, cue: cue)
    }

    @Test func promotesOnlyAConfidentAlternativeAndKeepsOthersStable() {
        var row = [entry(1, 10, prior: 10), entry(2, 9.9, prior: 9), entry(3, 9.8),
                   entry(4, 9.7), entry(5, 9.6), entry(6, 9.5)]
        InitialsRanker.promote(&row)
        #expect(row.map(\.key) == [3, 1, 2, 4, 5, 6])
    }

    @Test func preservesStrongLeadersCloseTiesAndTheFirstFive() {
        let choices = [
            [],
            [entry(1, 20)],
            [entry(1, 10, cue: 6.5), entry(2, 9.99)],
            [entry(1, 10, prior: 2), entry(2, 9.99)],
            [entry(1, 10, prior: 10, cue: 5), entry(2, 7.9)],
            [entry(1, 10, prior: 10), entry(2, 9.9, prior: 9), entry(3, 9.8, prior: 9),
             entry(4, 9.7, prior: 9), entry(5, 9.6, prior: 9), entry(6, 9.5)]
        ]
        for original in choices {
            var row = original
            InitialsRanker.promote(&row)
            #expect(row.map(\.key) == original.map(\.key))
        }
    }

    @Test func streamedFamiliarReadingsIncludePrunedWordsInDirectoryOrder() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Data/Language")
        let model = try AssociationModel(url: root.appending(path: "contexts.kbl"))
        let index = try #require(model.initials)
        let context = "今天下午我想去"
        for code in ["bj", "sh", "jsj", "zgsj"] {
            let letters = Array(code.utf8)
            let group = index.matches(letters, after: context)
            let memory = ContinuationMemory()
            // Track every live confirmation. Reconstructing the profile
            // after the loop would keep only one bounded history bucket.
            _ = memory.familiarWords()
            for term in group.suffix(48) {
                if let word = InitialsIndex.text(term.word, length: letters.count) {
                    memory.record(after: context, text: word)
                }
            }
            let profile = memory.familiarWords()
            let wanted = profile.keys(length: letters.count)
            let key = letters.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            let reference = index.readings([key], after: context, wanted: wanted)
            let collected = InitialsIndex.FamiliarMatches(profile)
            let list = index.shortlist(letters, after: context, cues: [:], semantic: [:],
                                       predicate: 0, model: model, familiar: collected)
            #expect(collected.readings.map(\.word) == reference.map(\.word))
            #expect(collected.readings.map(\.lift) == reference.map(\.lift))
            if code == "bj" { #expect(reference.count > list.count) }
        }
    }

    @Test func filteredReadingsMatchIndependentLookupsAndIgnoreDuplicates() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Data/Language")
        let index = try InitialsIndex(url: root.appending(path: "initials.kbr"))
        let keys = ["bj", "sh"]
        let codes = keys.map { $0.utf8.reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
        let context = "我想去"
        let expected = keys.flatMap { index.matches(Array($0.utf8), after: context) }
        let wanted = Set(["北京", "上海"].map(AssociationModel.history))
        let selected = index.readings([codes[0]] + codes, after: context, wanted: wanted)
        #expect(Set(selected.map(\.word)) == wanted)
        #expect(selected.count == wanted.count)
        #expect(selected.map(\.lift) == expected.filter { wanted.contains($0.word) }.map(\.lift))
        #expect(index.readings(codes, after: context).map(\.word) == expected.map(\.word))
        #expect(index.readings(codes, after: context, wanted: []).isEmpty)
        #expect(index.readings(codes, after: "想去。", wanted: wanted).isEmpty)
        #expect(index.readings([0, .max], after: context, wanted: wanted).isEmpty)
    }
}
