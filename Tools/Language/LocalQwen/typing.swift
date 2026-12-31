import AppKit
import KeyboardCore
import KeyboardPinyin

/// Native, in-process probe. Uses private NSTextViews, a real candidate panel,
/// separate disposable profiles, and no system events or surrounding text.
@MainActor private final class ObservedPredictor: LocalContinuationPredictor {
    let model: LocalQwen
    var attempts = 0, replies = 0
    init(_ model: LocalQwen) { self.model = model }
    var isAvailable: Bool { model.isAvailable }
    var isReady: Bool { model.isReady }
    func prewarm() { model.prewarm() }
    func stop() { model.stop() }
    func forecast(after context: String, candidates: [String], protectedPrefix: Int, timeout: Duration) async -> LocalForecast {
        attempts += 1
        let answer = await model.forecast(after: context, candidates: candidates,
                                          protectedPrefix: protectedPrefix, timeout: timeout)
        if !answer.scores.isEmpty { replies += 1 }
        return answer
    }
}

@main @MainActor private struct TypingProbe {
    @MainActor private final class Arm {
        let editor = TrialEditor(frame: NSRect(x: 0, y: 0, width: 800, height: 100))
        let runtime: Runtime
        let session: InputSession
        var keys = [UInt64](), commits = [UInt64]()

        init(index: Lexicon, resources: Bundle, directory: URL, predictor: ObservedPredictor?) throws {
            runtime = Runtime(lexicon: index, testMode: true, testDirectory: directory,
                              resources: resources, testPredictor: predictor)
            if predictor == nil { runtime.preferences.localQwenEnabled = false }
            runtime.panel.ignoresMouseEvents = true
            runtime.panel.alphaValue = 0.001
            session = InputSession(client: editor, runtime: runtime, deferPresentation: true)
            precondition(runtime.engine.hasWordMixer && runtime.engine.learningEnabled)
        }

        func report(_ name: String, predictor: ObservedPredictor?, ready: UInt64? = nil) {
            for (key, data) in [("letter", keys), ("space", commits)] {
                let sorted = data.sorted()
                let p = [50, 95, 99, 100].map { Double(sorted[(data.count * $0 + 99) / 100 - 1]) / 1000 }
                print(name, key, data.count, p[0], p[1], p[2], p[3],
                      predictor?.attempts ?? 0, predictor?.replies ?? 0,
                      ready.map { String(Double($0) / 1e6) } ?? "-", separator: "\t")
            }
        }

        func finish() {
            session.hide()
            runtime.flushLearning()
            runtime.diagnostics.flush()
        }

        func time(_ key: InputKey) -> UInt64 {
            let now = DispatchTime.now().uptimeNanoseconds
            let handled = session.send(key)
            let elapsed = DispatchTime.now().uptimeNanoseconds - now
            precondition(handled)
            return elapsed
        }

        func replay(_ prefix: String, _ spelling: String, gap: Duration, record: Bool) async throws {
            editor.string = ""
            for c in prefix { _ = time(.character(c)) }
            _ = time(.space)
            let context = editor.string
            precondition(!context.isEmpty && session.composition.context == context)
            for c in spelling {
                try await Task.sleep(for: gap)
                let elapsed = time(.character(c))
                if record { keys.append(elapsed) }
            }
            try await Task.sleep(for: gap)
            let selected = session.composition.candidates[0]
            precondition(session.composition.raw == spelling && selected.consumed == spelling.utf8.count)
            let elapsed = time(.space)
            if record { commits.append(elapsed) }
            precondition(editor.string == context + selected.text)
            session.hide()
        }
    }

    static func main() async throws {
        _ = NSApplication.shared
        let args = CommandLine.arguments
        let burst = args.last == "--burst"
        let cold = args.last == "--cold-on" || args.last == "--cold-off"
        let example = args.last == "--example"
        guard args.count == (burst || cold || example ? 4 : 3), let resources = Bundle(path: args[1]),
              let index = resources.url(forResource: "pinyin", withExtension: "kbd") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let lexicon = try Lexicon(url: index)
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let observed = ObservedPredictor(args[2] == "--bundled" ? LocalQwen(bundle: resources)
            : LocalQwen(directory: URL(filePath: args[2], directoryHint: .isDirectory)))
        let cases = [("zhuomian", "beijing"), ("mingtian", "tianqi"), ("xiugai", "daima"),
                     ("fasong", "youjian"), ("quwang", "bj"), ("zhongwen", "shurufa"),
                     ("chongxin", "bianyi"), ("diannao", "jianpna")]
        let header = "condition\tkey\tn\tp50_us\tp95_us\tp99_us\tmax_us\trequests\tnonempty\tready_ms"
        if cold {
            // One process per arm. Start typing as soon as the runtime exists.
            let enabled = args.last == "--cold-on"
            let arm = try Arm(index: lexicon, resources: resources, directory: directory, predictor: enabled ? observed : nil)
            defer {
                observed.stop()
                arm.finish()
            }
            let start = DispatchTime.now().uptimeNanoseconds
            var ready: UInt64?
            observed.model.stateChanged = { state in
                if state == .ready { ready = DispatchTime.now().uptimeNanoseconds - start }
            }
            for _ in 0..<6 {
                for (context, spelling) in cases {
                    try await arm.replay(context, spelling, gap: .milliseconds(10), record: true)
                }
            }
            let deadline = ContinuousClock.now + .seconds(75)
            while enabled && !observed.isReady && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            guard !enabled || observed.isReady else { throw CocoaError(.executableLoad) }
            print(header)
            arm.report(enabled ? "cold-on" : "cold-off", predictor: enabled ? observed : nil, ready: ready)
            return
        }
        let off = try Arm(index: lexicon, resources: resources, directory: directory.appending(path: "off"), predictor: nil)
        let on = try Arm(index: lexicon, resources: resources, directory: directory.appending(path: "on"), predictor: observed)
        defer {
            observed.stop()
            off.finish()
            on.finish()
        }
        let deadline = ContinuousClock.now + .seconds(60)
        while !observed.isReady && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(40)) }
        guard observed.isReady else { throw CocoaError(.executableLoad) }
        if example {
            for arm in [off, on] {
                try await arm.replay("lilunxuyaolianxi", "shijian", gap: .milliseconds(40), record: false)
                print(arm === on ? "on" : "off", arm.editor.string, separator: "\t")
            }
            guard off.editor.string == "理论需要联系时间", on.editor.string == "理论需要联系实践",
                  observed.replies > 0 else { throw CocoaError(.fileReadCorruptFile) }
            return
        }
        let gap = Duration.milliseconds(burst ? 5 : 20)
        for round in 0...(burst ? 40 : 10) {
            for i in cases.indices {
                let (context, spelling) = cases[(round + i) % cases.count]
                for arm in (round + i).isMultiple(of: 2) ? [off, on] : [on, off] {
                    try await arm.replay(context, spelling, gap: gap, record: round > 0)
                }
            }
            if round == 0 { observed.attempts = 0; observed.replies = 0 }
        }
        guard observed.replies > 0 else { throw CocoaError(.fileReadCorruptFile) }
        print(header)
        off.report("off", predictor: nil)
        on.report("on", predictor: observed)
    }
}
