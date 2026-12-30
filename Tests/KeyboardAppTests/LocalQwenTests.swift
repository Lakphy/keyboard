import Foundation
import Testing
@testable import keyboard

@MainActor struct LocalQwenTests {
    @Test func missingOrIncompleteRuntimeNeverReceivesARequest() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let client = LocalQwen(directory: directory)
        defer { client.stop() }
        #expect(!client.isAvailable)
        #expect(await client.predict(after: "明天我想去", candidates: ["上海"]).isEmpty)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("broken".utf8).write(to: directory.appending(path: "model.gguf"))
        #expect(!client.isAvailable)
        client.prewarm()
        #expect(!client.isReady)
    }

    @Test func inputIsBoundedAndOnlyHanziCrossThePipe() throws {
        for left in ["", "昨天", "明天\t我想去", "今天的银行卡", "您的验证码是", String(repeating: "人", count: 49)] {
            #expect(LocalQwenRow(context: left, candidates: ["北京"]) == nil)
        }
        #expect(LocalQwenRow(context: "明天我想去", candidates: ["上海\n北京"]) == nil)
        #expect(LocalQwenRow(context: "明天我想去", candidates: ["上海", "上海"]) == nil)
        let request = try #require(LocalQwenRow(context: "明天我想去", candidates: ["上", "北京", "密码", "上海"]))
        #expect(request.line == "明天我想去\t北京\t上海\n")
    }

    @Test func discoveriesAreLimitedAndProtectedSlotsDoNotMove() throws {
        let row = try #require(LocalQwenRow(context: "我正在修改桌面",
                                           candidates: ["设置", "默认", "是", "音乐", "图片", "软件", "去", "了", "机器"]))
        let result = row.merge("v1\t-9\t-8\t-13\t-9\t-12\t-14\t#\t背景\t-1\t壁纸\t-2\t文件\t-3")
        #expect(result.count == 9)
        #expect(result.prefix(3) == ["设置", "默认", "是"])
        #expect(result[6] == "去" && result[7] == "了")
        #expect(result.contains("背景") && result.contains("壁纸") && !result.contains("文件"))
        #expect(Set(result).count == result.count)
        let sparse = try #require(LocalQwenRow(context: "我正在修改桌面", candidates: []))
        #expect(sparse.merge("v1\t#\t桌面\t-1\t背景\t-2\t背景\t-3\t验证码\t-1\t图标\t-10") == ["背景"])
    }

    @Test func malformedOrNonFiniteResultsFallBackToTheEngine() throws {
        let row = try #require(LocalQwenRow(context: "明天我想去", candidates: ["北京"]))
        for line in ["", "v1\t-1", "v1\t-inf\t#", "v1\t2\t#", "v1\tnan\t#",
                     "v1\t0\t#\t上海", "v1\t-2\t#\tAB\t-1", "v1\t-2\t#\t上海\tNaN"] {
            #expect(row.merge(line).isEmpty)
        }
    }

    // Only an explicit local test directory opts into loading external weights.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["KEYBOARD_QWEN_TEST_DIR"] != nil))
    func realModelScoresWordsAndRecoversAfterCancellation() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["KEYBOARD_QWEN_TEST_DIR"])
        let client = LocalQwen(directory: URL(filePath: path, directoryHint: .isDirectory))
        defer { client.stop() }
        try #require(client.isAvailable)
        let link = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: path)
        defer { try? FileManager.default.removeItem(atPath: link.path) }
        #expect(!LocalQwen(directory: link).isAvailable)
        client.prewarm()
        let deadline = ContinuousClock.now + .seconds(60)
        while !client.isReady && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(40)) }
        try #require(client.isReady)
        let words = ["了", "的", "北京", "背景", "编辑"]
        let task = Task { await client.predict(after: "明天我想去", candidates: words, timeout: .seconds(1)) }
        await Task.yield()
        task.cancel()
        #expect(await task.value.isEmpty)
        // A cancelled dispatch may still be draining. The same warm process
        // must recover without requiring another call to prewarm().
        func nextScore() async throws -> [String] {
            for _ in 0..<100 {
                try #require(client.isReady)
                let row = await client.predict(after: "我正在修改桌面", candidates: words, timeout: .seconds(1))
                if !row.isEmpty { return row }
                try await Task.sleep(for: .milliseconds(10))
            }
            return []
        }
        let row = try await nextScore()
        #expect(row.firstIndex(of: "背景") ?? 9 < row.firstIndex(of: "北京") ?? 9)
        #expect(await client.predict(after: "我的身份证", candidates: words).isEmpty)
        #expect(await client.predict(after: "明天我想去", candidates: words, timeout: .milliseconds(1)).isEmpty)
        #expect(try await nextScore() == row)
        client.stop()
        #expect(!client.isReady)
    }
}
