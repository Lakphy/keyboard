import Foundation
import Testing
@testable import KeyboardPinyin

struct ContinuationMemoryTests {
    private let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
    private let baseline = ["徒步", "爬山", "露营", "攀岩", "散步"]

    @Test func protectedPrefixFollowsTheCurrentRowAndResetsOnEmptyQueries() throws {
        let engine = PinyinEngine(lexicon: try testLexicon("zhong hua ren min gong he guo\t中华人民共和国\t600"))
        #expect(engine.predictions(after: "中华人民", limit: 9).first == "共和国")
        #expect(engine.protectedContinuationPrefix == 1)
        engine.learningEnabled = true
        engine.continuationMemory = ContinuationMemory()
        for _ in 0..<2 { engine.recordContinuation(after: "修改桌面", text: "布局") }
        #expect(engine.predictions(after: "修改桌面", limit: 9).first == "布局")
        #expect(engine.protectedContinuationPrefix == 1)
        var protection = 0
        _ = engine.continuationMemory?.predictions(after: "修改桌面", baseline: ["布局", "背景"],
                                                   limit: 9, protectedPrefix: &protection)
        #expect(protection == 1)
        _ = engine.predictions(after: "", limit: 9)
        #expect(engine.protectedContinuationPrefix == 0)
        engine.learningEnabled = false
        _ = engine.predictions(after: "修改桌面", limit: 9)
        #expect(engine.protectedContinuationPrefix == 0)
    }

    @Test func abbreviationEvidenceCountsOnlyDirectConfirmationsEvenAfterReload() {
        let memory = ContinuationMemory(url: file)
        defer { memory.clear() }
        func first(_ store: ContinuationMemory) -> String? {
            var row = ["背景", "布局"]
            store.prioritize(&row, after: "桌面")
            return row.first
        }
        for _ in 0..<3 { memory.record(after: "了解桌面", text: "布局") }
        memory.record(after: "桌面", text: "布局")
        #expect(first(memory) == "背景")
        memory.record(after: "桌面", text: "布局")
        memory.record(after: "了解桌面", text: "布局")
        #expect(first(memory) == "布局")
        memory.flush()
        #expect(first(ContinuationMemory(url: file)) == "布局")
        for _ in 0..<256 { memory.record(after: "了解桌面", text: "布局") }
        #expect(first(memory) == "背景")
    }

    @Test func legacyAdjacencyCountsOnlyItsLastKnownDirectChoice() throws {
        let memory = ContinuationMemory(url: file)
        defer { memory.clear() }
        for _ in 0..<4 { memory.record(after: "了解桌面", text: "布局") }
        memory.record(after: "桌面", text: "布局")
        memory.flush()
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
        var snapshot = try #require(saved as? [String: Any])
        let histories = try #require(snapshot["histories"] as? [String: [[String: Any]]])
        snapshot["histories"] = histories.mapValues { row in
            row.map { $0.filter { $0.key != "directWeight" } }
        }
        try JSONSerialization.data(withJSONObject: snapshot).write(to: file, options: .atomic)
        let legacy = ContinuationMemory(url: file)
        defer { legacy.clear() }
        #expect(legacy.predictions(after: "桌面", baseline: [], limit: 1) == ["布局"])
        var row = ["背景", "布局"]
        legacy.prioritize(&row, after: "桌面")
        #expect(row.first == "背景")
        legacy.record(after: "桌面", text: "布局")
        legacy.prioritize(&row, after: "桌面")
        #expect(row.first == "布局")
    }

    @Test func aSingleChoiceIsReusableWithoutTakingOver() {
        let memory = ContinuationMemory()
        memory.record(after: "周末", text: "攀岩")
        #expect(memory.predictions(after: "周末", baseline: [], limit: 9) == ["攀岩"])
        #expect(memory.predictions(after: "周末", baseline: baseline, limit: 9)
                == ["徒步", "攀岩", "爬山", "露营", "散步"])
        #expect(memory.predictions(after: "周末", baseline: ["攀岩", "徒步"], limit: 2) == ["攀岩", "徒步"])
        #expect(memory.predictions(after: "周末", baseline: baseline, limit: 1) == ["徒步"])
        #expect(memory.predictions(after: "周末", baseline: baseline, limit: -1).isEmpty)
        memory.record(after: "周末", text: "攀岩")
        #expect(memory.predictions(after: "周末", baseline: baseline, limit: 1) == ["攀岩"])
        memory.clear()
        #expect(memory.predictions(after: "周末", baseline: baseline, limit: 9) == baseline)
    }

    @Test func repeatedUnambiguousLongContextsRetainOnlyASecondarySlot() {
        let memory = ContinuationMemory(url: file)
        defer { memory.clear() }
        for _ in 0..<4 { memory.record(after: "周末准备", text: "骑行") }
        memory.record(after: "下周计划", text: "远足")
        for _ in 0..<4_096 { memory.record(after: "讨论项目", text: "进展") }
        memory.flush()
        let restored = ContinuationMemory(url: file)
        #expect(restored.predictions(after: "周末准备", baseline: baseline, limit: 2) == ["徒步", "骑行"])
        #expect(restored.predictions(after: "明天准备", baseline: baseline, limit: 9) == baseline)
        #expect(restored.predictions(after: "下周计划", baseline: baseline, limit: 9) == baseline)
    }

    @Test func historySpecificityAndSingleCharacterCommits() {
        let memory = ContinuationMemory()
        memory.record(after: "要去上海", text: "出差")
        #expect(memory.predictions(after: "赶到上海", baseline: [], limit: 9) == ["出差"])
        #expect(memory.predictions(after: "北海", baseline: [], limit: 9).isEmpty)
        #expect(memory.predictions(after: "海", baseline: [], limit: 9).isEmpty)
        memory.record(after: "赶到上海", text: "接机")
        #expect(memory.predictions(after: "要去上海", baseline: [], limit: 2) == ["出差", "接机"])
        #expect(memory.predictions(after: "赶到上海", baseline: [], limit: 2) == ["接机", "出差"])
        memory.record(after: "喝", text: "红")
        memory.record(after: "喝红", text: "茶")
        #expect(memory.predictions(after: "喝", baseline: [], limit: 1) == ["红"])
        #expect(memory.predictions(after: "喝红", baseline: [], limit: 1) == ["茶"])
    }

    @Test func specificEvidenceCanBreakATieWithoutTransferringFirstPlaceToASuffix() {
        let memory = ContinuationMemory()
        memory.record(after: "周末准备", text: "骑行")
        #expect(memory.predictions(after: "周末准备", baseline: baseline, limit: 1) == ["骑行"])
        #expect(memory.predictions(after: "明天准备", baseline: baseline, limit: 1) == ["徒步"])
        memory.record(after: "出游", text: "爬山")
        #expect(memory.predictions(after: "出游", baseline: baseline, limit: 1) == ["爬山"])
    }

    @Test func recentTopicNeedsAnIndependentRunnerUpBeforeItCanLead() {
        let memory = ContinuationMemory()
        memory.record(after: "假日", text: "爬山")
        #expect(memory.predictions(after: "活动", baseline: baseline, limit: 1) == ["徒步"])
        memory.record(after: "户外", text: "爬山")
        #expect(memory.predictions(after: "活动", baseline: baseline, limit: 1) == ["爬山"])
        #expect(memory.predictions(after: "无关", baseline: ["阅读"], limit: 9) == ["阅读"])
    }

    @Test func frequencyRecencyAndRowPrefixes() {
        let memory = ContinuationMemory()
        for _ in 0..<4 { memory.record(after: "周末", text: "攀岩") }
        memory.record(after: "周末", text: "骑车")
        #expect(memory.predictions(after: "周末", baseline: baseline, limit: 1) == ["攀岩"])
        for _ in 0..<6 { memory.record(after: "周末", text: "骑车") }
        let row = memory.predictions(after: "周末", baseline: baseline, limit: 9)
        #expect(row.first == "骑车")
        #expect(Set(row).count == row.count)
        for limit in 0...9 {
            #expect(memory.predictions(after: "周末", baseline: baseline, limit: limit) == Array(row.prefix(limit)))
        }
        for _ in 0..<1_300 { memory.record(after: "开会", text: "讨论") }
        #expect(memory.predictions(after: "周末", baseline: baseline, limit: 9) == baseline)
    }

    @Test func aSharedLastCharacterNeedsIndependentSupport() {
        let memory = ContinuationMemory()
        for _ in 0..<4 { memory.record(after: "天气", text: "预报") }
        #expect(memory.predictions(after: "生气", baseline: [], limit: 9).isEmpty)
        let supported = ["质量", "指数", "预报"]
        #expect(memory.predictions(after: "空气", baseline: supported, limit: 2) == ["质量", "预报"])
    }

    @Test func topicalReuseNeedsRecentRepetitionAndBaselineSupport() {
        let memory = ContinuationMemory()
        memory.record(after: "去", text: "攀岩")
        #expect(memory.predictions(after: "户外", baseline: baseline, limit: 4) == Array(baseline.prefix(4)))
        memory.record(after: "练习", text: "攀岩")
        #expect(memory.predictions(after: "户外", baseline: baseline, limit: 2) == ["徒步", "攀岩"])
        #expect(memory.predictions(after: "别处", baseline: [], limit: 9).isEmpty)
        let unrelated = ["散步", "赏花", "远足", "跑步", "下棋", "拍照", "攀岩"]
        #expect(memory.predictions(after: "别处", baseline: unrelated, limit: 9) == unrelated)
        for _ in 0..<64 { memory.record(after: "这次", text: "可以") }
        #expect(memory.predictions(after: "户外", baseline: baseline, limit: 9) == baseline)
        let functional = ["应该", "最好", "可以"]
        #expect(memory.predictions(after: "也许", baseline: functional, limit: 9) == functional)
    }

    @Test func invalidAndLongSelectionsLeaveNoTrace() {
        let memory = ContinuationMemory(url: file)
        defer { memory.clear() }
        for invalid in ["", "email", "四a", "中。文", "二三4", "事情做好了吗", "🍃", "学\u{301}"] {
            memory.record(after: "今天", text: invalid)
        }
        for invalid in ["", "abc", "项目。", "参1", "好👍"] {
            memory.record(after: invalid, text: "测试")
        }
        #expect(memory.predictions(after: "今天", baseline: [], limit: 9).isEmpty)
        memory.flush()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func undoAtCapacityRestoresPrunedSuffixesAndClockAcrossRestart() throws {
        let memory = ContinuationMemory(url: file)
        defer { memory.clear() }
        for code in 0x4E00..<(0x4E00 + ContinuationMemory.capacity) {
            memory.record(after: String(try #require(Unicode.Scalar(code))), text: "提交")
        }
        func snapshot() throws -> NSDictionary {
            memory.flush()
            return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? NSDictionary)
        }
        let before = try snapshot()
        let undo = try #require(memory.learn(after: "准备下班", text: "回家", reversible: true))
        let trimmed = try snapshot()
        let buckets = try #require(trimmed["histories"] as? NSDictionary)
        #expect(buckets.count == ContinuationMemory.capacity)
        undo()
        let restored = try snapshot()
        #expect(before.isEqual(restored))
        let reopened = ContinuationMemory(url: file)
        #expect(reopened.predictions(after: "准备下班", baseline: [], limit: 1).isEmpty)
        #expect(reopened.predictions(after: String(try #require(Unicode.Scalar(0x4DFF + ContinuationMemory.capacity))), baseline: [], limit: 1) == ["提交"])
    }

    @Test func persistedHistoryIsBoundedAndDoesNotContainTheOriginalContext() throws {
        let memory = ContinuationMemory(url: file)
        defer { memory.clear() }
        for code in 0x4E00...(0x4E50 + ContinuationMemory.capacity) {
            memory.record(after: String(try #require(Unicode.Scalar(code))), text: "提交")
        }
        for word in ["回家", "聚餐", "看书", "出门", "跑步", "散步"] {
            memory.record(after: "准备下班", text: word)
        }
        memory.flush()
        let bytes = try Data(contentsOf: file)
        let json = String(decoding: bytes, as: UTF8.self)
        #expect(!json.contains("下班"))
        let root = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let histories = try #require(root["histories"] as? [String: [Any]])
        #expect(histories.count == ContinuationMemory.capacity)
        #expect(histories.values.allSatisfy { $0.count <= 4 })
        let restored = ContinuationMemory(url: file)
        #expect(restored.predictions(after: "准备下班", baseline: [], limit: 1) == ["散步"])
        #expect(restored.predictions(after: "一", baseline: [], limit: 1).isEmpty)
        #expect(restored.predictions(after: "工作", baseline: ["保存", "撤销", "提交"], limit: 3) == ["保存", "撤销", "提交"])
    }

    @Test func pendingWritesCannotRecreateClearedFile() async throws {
        try Data("broken JSON".utf8).write(to: file)
        let memory = ContinuationMemory(url: file)
        defer { memory.clear() }
        #expect(memory.predictions(after: "现在", baseline: [], limit: 9).isEmpty)
        memory.record(after: "现在", text: "出发")
        memory.flush()
        #expect(ContinuationMemory(url: file).predictions(after: "现在", baseline: [], limit: 1) == ["出发"])
        memory.record(after: "现在", text: "回去")
        memory.clear()
        memory.flush()
        try await Task.sleep(for: .milliseconds(650))
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(memory.predictions(after: "现在", baseline: [], limit: 9).isEmpty)
    }

    @Test func backgroundWriterIncludesLaterCommitsAndRejectsMalformedChoices() async throws {
        let memory = ContinuationMemory(url: file)
        defer { memory.clear() }
        memory.record(after: "地铁", text: "换乘")
        memory.record(after: "旅途", text: "平安")
        for _ in 0..<40 {
            if FileManager.default.fileExists(atPath: file.path) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let restored = ContinuationMemory(url: file)
        #expect(restored.predictions(after: "地铁", baseline: [], limit: 1) == ["换乘"])
        #expect(restored.predictions(after: "旅途", baseline: [], limit: 1) == ["平安"])
        let saved = try String(contentsOf: file, encoding: .utf8)
        let malformed = saved.replacingOccurrences(of: "平安", with: "unsafe")
        try Data(malformed.utf8).write(to: file, options: .atomic)
        let ignored = ContinuationMemory(url: file)
        #expect(ignored.predictions(after: "旅途", baseline: [], limit: 1).isEmpty)
    }
}
