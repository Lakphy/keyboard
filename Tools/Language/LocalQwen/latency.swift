// Compile with Sources/keyboard/LocalQwen*.swift in Release mode. Synthetic inputs only.
import Foundation

@main struct LocalQwenLatency {
    @MainActor static func main() async throws {
        guard CommandLine.arguments.count == 2 else { exit(2) }
        let model = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
        let qwen = LocalQwen(directory: model)
        defer { qwen.stop() }
        guard qwen.isAvailable else { throw Failure.unavailable }
        let start = ContinuousClock.now
        qwen.prewarm()
        while !qwen.isReady && ContinuousClock.now < start + .seconds(60) {
            try await Task.sleep(for: .milliseconds(30))
        }
        guard qwen.isReady else { throw Failure.unavailable }
        print("ready_s", start.duration(to: .now))
        let cases = [
            ("明天我想去", ["北京", "看看", "厕所", "重庆", "西安", "你家", "厦门", "大理", "成都"]),
            ("我正在修改桌面", ["了", "的", "版本", "上", "游戏", "软件", "出版", "更新", "壁纸"]),
            ("帮我把文件发到", ["了", "的", "你的", "里面", "自己", "手机", "公司", "网上", "邮箱"]),
            ("为了赶上今天的", ["考试", "课", "飞机", "活动", "看到", "学习", "一起", "一切", "文件"])
        ]
        var times = [Double]()
        for i in 0...40 {
            let (left, words) = cases[i % cases.count]
            let now = ContinuousClock.now
            let row = await qwen.predict(after: left, candidates: words)
            let elapsed = now.duration(to: .now).components
            let ms = Double(elapsed.seconds) * 1e3 + Double(elapsed.attoseconds) / 1e15
            guard !row.isEmpty else { throw Failure.missingReply }
            if i < 4 { print(i, ms, left, row) }
            if i > 0 { times.append(ms) }
        }
        times.sort()
        print("n/p50_ms/p95_ms/max_ms", times.count, times[19], times[37], times[39])

        // Repeatedly miss the display deadline or resume typing. No new
        // warm-up is allowed between the first and last successful scores.
        var discarded = 0, skips = 0
        let (left, words) = cases[1]
        let expected = await qwen.predict(after: left, candidates: words, timeout: .seconds(1))
        guard !expected.isEmpty else { throw Failure.missingReply }
        for i in 0..<24 {
            let (old, _) = cases[i.isMultiple(of: 2) ? 0 : 2]
            let timeout: Duration = i.isMultiple(of: 2) ? .milliseconds(3) : .seconds(1)
            let task = Task { await qwen.predict(after: old, candidates: words, timeout: timeout) }
            if !i.isMultiple(of: 2) {
                try await Task.sleep(for: .milliseconds(3))
                task.cancel()
            }
            if await task.value.isEmpty { discarded += 1 }
            let deadline = ContinuousClock.now + .seconds(2)
            while true {
                guard qwen.isReady, ContinuousClock.now < deadline else { throw Failure.unavailable }
                let row = await qwen.predict(after: left, candidates: words, timeout: .seconds(1))
                if row.isEmpty {
                    skips += 1
                    try await Task.sleep(for: .milliseconds(10))
                    continue
                }
                guard row == expected else { throw Failure.inconsistent }
                break
            }
        }
        print("interrupted/discarded/skipped_while_busy/recovered", 24, discarded, skips, 24)
    }
    enum Failure: Error { case unavailable, missingReply, inconsistent }
}
