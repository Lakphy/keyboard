import Foundation
@testable import KeyboardPinyin
import Testing

struct ExpandedIndexTests {
    private let resource = URL(filePath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Data/Language/expanded.kbx")

    @Test func retrievesWholeWordsWithoutSeeds() throws {
        let index = try ExpandedIndex(url: resource)
        #expect(index.vocabularyCount >= 32_000)
        let words = index.suggestions(after: "中国人民")
        let army = try #require(words.first { $0.word == AssociationModel.history("解放军") })
        #expect(army.depth == 4)
        #expect(army.article > 0)
        #expect(army.agreement > 1)
        let study = index.suggestions(after: "我在写")
        #expect(study.contains { $0.word == AssociationModel.history("作业") && $0.chat > 0 })
        #expect(study.contains { $0.word == AssociationModel.history("论文") })
        let outing = index.suggestions(after: "天气好我们一起出去")
        #expect(outing.contains { $0.related > 0 && $0.terminal > 0 })
    }

    @Test func boundedAndDeterministic() throws {
        let index = try ExpandedIndex(url: resource)
        for context in ["我在写", "天气好我们一起出去", "一起", "今天想吃", "现代计算机"] {
            let hits = index.suggestions(after: context, limit: .max)
            #expect(!hits.isEmpty && hits.count <= 32)
            #expect(index.suggestions(after: context, limit: 3) == Array(hits.prefix(3)))
            #expect(Set(hits.map(\.word)).count == hits.count)
            for hit in hits {
                #expect(hit.word > UInt16.max)
                #expect(hit.support >= 3 && hit.agreement > 0)
                #expect(hit.score > 0 && hit.score <= 1)
                #expect([hit.chat, hit.article, hit.related, hit.terminal].allSatisfy { (0...1).contains($0) })
            }
            for (a, b) in zip(hits, hits.dropFirst()) {
                #expect(a.score > b.score || (a.score == b.score && a.word < b.word))
            }
        }
    }

    @Test func respectsBoundariesAndRejectsTruncation() throws {
        let index = try ExpandedIndex(url: resource)
        for context in ["", "😀", "我在写，", "中国人民A"] {
            #expect(index.suggestions(after: context).isEmpty)
        }
        #expect(index.suggestions(after: "我在写", limit: 0).isEmpty)
        #expect(index.suggestions(after: "我在写", limit: -1).isEmpty)
        #expect(index.suggestions(after: "明天。我在写") == index.suggestions(after: "我在写"))
        let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let header = try Data(contentsOf: resource, options: .mappedIfSafe).prefix(4_194_340)
        try header.write(to: scratch)
        #expect(throws: AssociationModel.Failure.self) { try ExpandedIndex(url: scratch) }
        try header.prefix(5).write(to: scratch)
        #expect(throws: AssociationModel.Failure.self) { try ExpandedIndex(url: scratch) }
    }
}
