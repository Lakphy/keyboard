import Foundation
import KeyboardCore
@testable import KeyboardPinyin
import Testing

struct ContextWorkspaceTests {
    private let folder = URL(filePath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Data/Language")
    private let sentence = "今天我们一起出去吃好吃的东西然后去"

    @Test func incrementalAttentionMatchesFreshIncludingSlidingWindowAndBoundaries() throws {
        let model = try ContextModel(directory: folder)
        let workspace = ContextWorkspace()
        #expect(workspace.state(after: String(sentence.prefix(12)), model: model) == nil)
        let state = try #require(workspace.state(after: sentence, model: model))
        // Reference logits from the pre-quantization training checkpoint.
        for (ch, reference) in [("了", Float(6.367)), ("吃", 6.053), ("看", 5.618)] {
            let token = model.id(try #require(ch.utf16.first))
            #expect(abs(model.score(token, state) - reference) < 0.24)
        }
        #expect(workspace.state(after: sentence, model: model) == state)
        #expect(workspace.reused == sentence.count)
        var prefix = sentence
        for char in String(repeating: "北京大学", count: 10) {
            prefix.append(char)
            let fresh = ContextWorkspace().state(after: prefix, model: model)
            #expect(workspace.state(after: prefix, model: model) == fresh)
            #expect(workspace.reused == min(47, prefix.count - 1))
        }
        #expect(workspace.state(after: prefix + "。今天", model: model) == nil)
        #expect(workspace.reused == 0)
        workspace.reset()
        #expect(workspace.state(after: sentence, model: model) == state)
        #expect(workspace.reused == 0)
    }

    @Test func corruptFloatWeightsAreRejectedEvenWithValidLengthAndVocabulary() throws {
        let tmp = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let original = try Data(contentsOf: folder.appending(path: "context.kbc"))
        let firstScale = 28 + 2 * ContextModel.count
        let lastBias = original.count - 8192 * 8 - ContextModel.total * 96 - 4
        for (offset, value) in [(firstScale + 16, Float.nan), (lastBias, Float.infinity)] {
            var damaged = original
            withUnsafeBytes(of: value) { damaged.replaceSubrange(offset..<(offset + 4), with: $0) }
            try damaged.write(to: tmp.appending(path: "context.kbc"))
            #expect(throws: (any Error).self) { try ContextModel(directory: tmp) }
        }
    }

    @Test func actualCoreMLProjectionMatchesScalarPathForWordsAndCharacters() async throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let image = tmp.appending(path: "context.kbc")
        try Data("KBC2".utf8).write(to: image)
        #expect(throws: (any Error).self) { try ContextModel(directory: tmp) }
        try fm.removeItem(at: image)
        try fm.copyItem(at: folder.appending(path: "context.kbc"), to: image)
        let tool = Process()
        tool.executableURL = URL(filePath: "/usr/bin/xcrun")
        tool.arguments = ["coremlcompiler", "compile", folder.appending(path: "Context.mlmodel").path, tmp.path]
        tool.standardOutput = FileHandle.nullDevice
        try tool.run()
        tool.waitUntilExit()
        try #require(tool.terminationStatus == 0)
        let model = try ContextModel(directory: tmp)
        #expect(!model.hasCoreML)
        let initial = try #require(ContextWorkspace().state(after: sentence, model: model))
        let fallback = model.logits(initial)
        for _ in 0..<200 where !model.hasCoreML { try await Task.sleep(for: .milliseconds(25)) }
        try #require(model.hasCoreML)
        let state = try #require(ContextWorkspace().state(after: sentence, model: model))
        let scores = model.logits(state)
        #expect(scores.count == 12288)
        var error: Float = 0
        for i in scores.indices { error = max(error, abs(scores[i] - fallback[i])) }
        #expect(error < 0.001)
        for i in ContextModel.count..<ContextModel.total {
            guard model.termID(model.term(i)) == i else { Issue.record("Word identity mismatch"); return }
        }
        var suggestions = ["吃", "玩", "睡觉", "北京", "好", "看看", "看", "上海", "了"]
        ContextWorkspace().rerank(&suggestions, after: sentence, model: model)
        #expect(suggestions.count == 9 && Set(suggestions).count == 9)
    }

    @Test func explicitReadingsAndUnconsumedPrefixesStayProtected() throws {
        let model = try ContextModel(directory: folder)
        let workspace = ContextWorkspace()
        var row = [Candidate("背景", consumed: 2), Candidate("北京", consumed: 2)]
        workspace.rerank(&row, length: 2, after: "这次去北京开会再去", model: model)
        #expect(row[0].text == "北京")
        for item in [Candidate("北京", consumed: 1), Candidate("北京", consumed: 2, isSupplementary: true)] {
            var guarded = [Candidate("背景", consumed: 2), item]
            workspace.rerank(&guarded, length: 2, after: "这次去北京开会再去", model: model)
            #expect(guarded[0].text == "背景")
        }
    }

    @Test func localAdaptationIsContextSpecificReversibleAndBounded() throws {
        let model = try ContextModel(directory: folder)
        let memory = OnlineAdaptation()
        func result(_ context: String) -> [String] {
            var list = ["背景", "北京"]
            memory.rerank(&list, after: context, model: model)
            return list
        }
        let trip = "我们准备坐飞机去旅行"
        let stale = memory.learn(text: "北京", after: trip, model: model)
        #expect(result(trip).first == "背景")
        let recent = memory.learn(text: "北京", after: trip, model: model)
        stale?()
        #expect(result(trip).first == "北京")
        #expect(result("请帮我调整桌面壁纸").first == "背景")
        recent?()
        #expect(result(trip).first == "背景")
        #expect(memory.learn(text: "abc", after: trip) == nil)
        for i in 0...300 {
            _ = memory.learn(text: "词" + String(Unicode.Scalar(0x4e00 + i)!), after: trip)
        }
        #expect(memory.count == 256)
        #expect(result(trip).first == "背景")
    }
}
