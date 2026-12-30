import Foundation
@testable import KeyboardPinyin
import Testing

struct WordLinkTests {
    private let root = URL(filePath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Data/Language")

    private func engine() throws -> PinyinEngine {
        let e = PinyinEngine(lexicon: try testLexicon("wo\t我\t800"))
        e.languageModel = try AssociationModel(url: root.appending(path: "contexts.kbl"))
        return e
    }

    @Test func wholeWordsAndStableRows() throws {
        let e = try engine()
        for (context, term) in [("你最近", "怎么样"), ("今天天气", "怎么样"), ("周末", "愉快"),
                                ("谢谢", "你"), ("哈哈", "哈哈"), ("一帆", "风顺"), ("日积", "月累")] {
            let result = e.predictions(after: context, limit: 15)
            #expect(result.first == term)
            #expect(result.count <= 9 && Set(result).count == result.count)
            #expect(e.predictions(after: "前文。" + context, limit: 9) == result)
            #expect(e.predictions(after: context + "。", limit: 9).isEmpty)
            for n in 0...9 {
                #expect(e.predictions(after: context, limit: n) == Array(result.prefix(n)))
            }
        }
    }

    @Test func personalOverlayRequiresOptIn() throws {
        let e = try engine()
        let memory = ContinuationMemory()
        e.continuationMemory = memory
        let standard = e.predictions(after: "周末", limit: 9)
        e.recordContinuation(after: "周末", text: "攀岩")
        e.learningEnabled = true
        #expect(e.predictions(after: "周末", limit: 9) == standard)
        e.recordContinuation(after: "周末", text: "攀岩")
        #expect(e.predictions(after: "周末", limit: 2) == ["愉快", "攀岩"])
        e.recordContinuation(after: "周末", text: "攀岩")
        #expect(e.predictions(after: "周末", limit: 1) == ["攀岩"])
        e.learningEnabled = false
        #expect(e.predictions(after: "周末", limit: 9) == standard)
        e.learningEnabled = true
        memory.clear()
        #expect(e.predictions(after: "周末", limit: 9) == standard)
    }

    // One row across two hash buckets, then a complete character-prior table.
    private func fixture(score: UInt64 = 20000, context: String = "问") -> Data {
        let key = AssociationModel.history(context)
        let bucket = (key &* 0x9e3779b97f4a7c15) >> 63
        var data = Data()
        func write(_ value: UInt64, _ width: Int = 4) {
            for i in 0..<width { data.append(UInt8(truncatingIfNeeded: value >> (8 * i))) }
        }
        for value: UInt64 in [0x3154424b, 60 + 0x5200, 1, 1, 48, 60, 0, 1 - bucket, 1] { write(value) }
        write(key, 8)
        write(48)
        write(1, 1)
        write(255, 1)
        write(AssociationModel.history("行程"), 8)
        write(score, 2)
        data.append(Data(repeating: 89, count: 0x5200))
        return data
    }

    @Test func writtenSuffixNeedsMoreContextWhenNoKeysWereTyped() throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let word = AssociationModel.history("行程")
        let history = AssociationModel.history("明天想问")
        try fixture(context: "想问").write(to: url)
        let pair = try WordLinkIndex(url: url)
        #expect(pair.collocations(after: history, allowPair: true)[word] == 0.25)
        #expect(pair.collocations(after: history, allowPair: false).isEmpty)
        #expect(pair.collocations(after: AssociationModel.history("想。问"), allowPair: true).isEmpty)
        try fixture(context: "天想问").write(to: url, options: .atomic)
        let triple = try WordLinkIndex(url: url)
        #expect(triple.collocations(after: history, allowPair: false)[word] == 0.25)
        #expect(triple.collocations(after: AssociationModel.history("现在想问"), allowPair: false).isEmpty)
    }

    @Test func writtenModelIsOptionalAndDamagedDataFallsBack() throws {
        let base = root.appending(path: "contexts.kbl")
        let model = try AssociationModel(url: base)
        #expect(model.hasWrittenLinks)
        let tmp = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let files = FileManager.default
        try files.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: tmp) }
        for name in ["contexts.kbl", "next.kbw", "topics.kbs", "links.kbt", "initials.kbr"] {
            try files.createSymbolicLink(at: tmp.appending(path: name), withDestinationURL: root.appending(path: name))
        }
        let url = tmp.appending(path: "contexts.kbl")
        let without = try AssociationModel(url: url)
        #expect(!without.hasWrittenLinks)
        try Data([1, 2, 3]).write(to: tmp.appending(path: "written.kbt"))
        let damaged = try AssociationModel(url: url)
        #expect(!damaged.hasWrittenLinks)
        let context = "第三次经济刺激"
        let history = AssociationModel.history(context)
        #expect(model.predictions(history, after: context, limit: 1) == ["计划"])
        #expect(without.predictions(history, after: context, limit: 9) ==
                damaged.predictions(history, after: context, limit: 9))
        #expect(without.abbreviationEvidence(after: context) == damaged.abbreviationEvidence(after: context))
    }

    @Test func invalidListsNeverReadPastThePayload() throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let data = fixture()
        try data.write(to: url)
        let index = try WordLinkIndex(url: url)
        #expect(index.rerank("我想问", baseline: [], limit: 9) == ["行程"])
        #expect(index.rerank("我想看", baseline: [], limit: 9).isEmpty)
        for (position, byte) in [(28, 8), (44, 0), (44, 60), (48, 0), (48, 2), (51, 255)] {
            var damaged = data
            damaged[position] = UInt8(byte)
            try damaged.write(to: url, options: .atomic)
            let invalid = try WordLinkIndex(url: url)
            #expect(invalid.rerank("问", baseline: ["好"], limit: 9) == ["好"])
        }
        for size in [0, 23, 24, 59, 60, data.count - 1] {
            try data.prefix(size).write(to: url, options: .atomic)
            #expect(throws: AssociationModel.Failure.self) { try WordLinkIndex(url: url) }
        }
    }

    @Test func aRelatedTopicCanSurfaceAWeakCorpusCandidate() throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try fixture(score: 2600).write(to: url)
        let index = try WordLinkIndex(url: url)
        let memory = ContinuationMemory()
        let row = ["好", "题", "问", "路", "候", "我", "你", "他", "她"]
        #expect(index.rerank("问", baseline: row, limit: 9) == row)
        memory.record(after: "确认", text: "行程")
        let recent = memory.recentWords()
        #expect(index.rerank("问", baseline: row, limit: 9, recent: recent).contains("行程"))
        #expect(index.rerank("答", baseline: row, limit: 9, recent: recent) == row)
        for _ in 0..<64 { memory.record(after: "我", text: "想") }
        #expect(index.rerank("问", baseline: row, limit: 9, recent: memory.recentWords()) == row)
    }

    @Test func calibrationRetainsCuratedWordsAndRespectsPageLimits() throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try fixture().write(to: url)
        let index = try WordLinkIndex(url: url)
        let baseline = ["时间", "地点", "会议", "消息", "出发", "预订", "几点", "吗", "吧"]
        let signals = [
            AssociationModel.history("行程"): TopicIndex.Signal(adjacent: 0.3, related: 0.12),
            AssociationModel.history("表"): TopicIndex.Signal(adjacent: 0.2),
        ]
        func ranked(_ limit: Int, _ familiarity: Double?) -> [String] {
            index.rerank("明天开会", baseline: baseline, limit: limit,
                         signals: signals, protected: "时间", familiarity: familiarity)
        }
        let row = ranked(9, 4)
        #expect(row.first == "时间")
        #expect(row.contains("行程"))
        #expect(row.contains("表"))
        #expect(!ranked(9, nil).contains("表"))
        #expect(row.count == Set(row).count)
        for limit in 0...9 {
            #expect(ranked(limit, 4) == Array(row.prefix(limit)))
        }
    }

    @Test func unfamiliarHistoryCanUseMoreLexicalEvidence() {
        let unfamiliar = ContinuationRanking(familiarity: 4, topic: 0.12)
        let familiar = ContinuationRanking(familiarity: 30, topic: 0.12)
        let key = AssociationModel.history("行程")
        let hit = ContinuationRanking.features(key, index: 9, leader: 0, history: 0,
            standalone: 0, suffix: 0, lexical: .init(adjacent: 0.1, related: 0.12))
        #expect(unfamiliar.score(hit, prior: 9, wholeWord: true)
                > familiar.score(hit, prior: 9, wholeWord: true))
    }
}
