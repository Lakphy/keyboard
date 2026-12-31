// Compiled by spelling.py. Replay actual Composition.handle, including mixed
// English candidates. A request only receives preceding text, never a label.
import CryptoKit
import Foundation
import KeyboardCore
import KeyboardEnglish
import KeyboardPinyin

#if BASELINE
private typealias SpellingRanker = Never
#endif

private struct Example {
    let context: String
    let target: String
    let tasks: [(String, [String])]

    init(_ line: String) {
        let fields = line.split(separator: "\t").map(String.init)
        precondition(fields.count == 7)
        context = fields[0]
        target = fields[1]
        tasks = [(fields[2], fields[6] == "1" ? ["full", "homophone"] : ["full"]),
                 (fields[3], ["initials"]), (fields[4], ["typo", fields[5]])]
    }
}

@main @MainActor private struct SpellingReplay {
    let engine: PinyinEngine
    let english: EnglishEngine
    let learning: LearningStore?

    init() throws {
        let directory = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
        let profile = ProcessInfo.processInfo.environment["REPLAY_PROFILE"].map { URL(filePath: $0, directoryHint: .isDirectory) }
        learning = profile.map { LearningStore(url: $0.appending(path: "learned.json")) }
        engine = PinyinEngine(lexicon: try Lexicon(url: URL(filePath: CommandLine.arguments[3])), learning: learning)
        engine.languageModel = try AssociationModel(url: directory.appending(path: "contexts.kbl"))
        precondition(engine.loadContextModel(in: directory) && engine.hasWordMixer && PinyinEngine.hasEmojiData)
        if let profile {
            try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
            engine.continuationMemory = ContinuationMemory(url: profile.appending(path: "continuations.json"))
            engine.learningEnabled = true
            try engine.configurePersonalization(directory: profile, enabled: true, scenarios: true)
            try engine.configureAdaptation(file: profile.appending(path: "topics.json"), persist: true)
            engine.scenario = .document
        }
        #if !BASELINE
        precondition(!engine.lexicon.forecastReadings(for: "背景").isEmpty, "Rebuild pinyin.kbd with make app")
        #endif
        english = EnglishEngine(vocabulary: try String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8))
    }

    // Identical feedback for every arm, and only AFTER all three spellings
    // have been evaluated. Do not train a shortcut for an invented typo or
    // join two unrelated examples into a made-up compound.
    func learn(_ sample: Example) {
        guard learning != nil else { return }
        engine.resetPersonalContext()
        _ = engine.learnConfirmed(input: sample.tasks[0].0, text: sample.target, after: sample.context)
        engine.resetPersonalContext()
    }

    struct Trial {
        let times: [UInt64]
        let menu: [Candidate]

        func reportTime(_ arm: String, _ group: String) {
            print("time", arm, group, times.map(String.init).joined(separator: "\t"), separator: "\t")
        }

        func reportRank(_ arm: String, _ index: Int, _ groups: [String], _ target: String, _ count: Int) {
            let rank = menu.prefix(9).firstIndex { $0.consumed == count && $0.text == target }.map { $0 + 1 } ?? 0
            let head = menu.first.map { "\($0.consumed)/\($0.text)" } ?? ""
            let token = Data(SHA256.hash(data: Data(head.utf8))).base64EncodedString()
            for group in groups {
                print("rank", index, group, arm, rank, token, separator: "\t")
            }
        }
    }

    // A fresh incremental graph for every arm. The synchronous timing covers
    // composition through candidate reordering only, excluding harness output,
    // construction, host communication, layout and all GPU response waits.
    func type(_ code: String, after context: String, ranker: SpellingRanker? = nil, start: Int = .max) -> Trial {
        let composition = Composition(engine: engine, pageSize: 9, suggestions: english)
        composition.context = context
        var times = [UInt64]()
        for (index, letter) in code.enumerated() {
            let begin = DispatchTime.now().uptimeNanoseconds
            _ = composition.handle(.character(letter))
            #if !BASELINE
            if index >= start { ranker?.apply(to: composition, engine: engine) }
            #endif
            times.append(DispatchTime.now().uptimeNanoseconds - begin)
        }
        precondition(composition.raw == code)
        return Trial(times: times, menu: composition.candidates)
    }

    #if !BASELINE
    // Replay one measured model completion at three deterministic key rates.
    // The first letter starts the request, so only K-1 intervals are available.
    // Identical arrival positions share a trial. Cached gives the upper bound
    // on how often the synchronous ranker runs, not a claim of zero GPU delay.
    func compare(_ sample: Example, index: Int, worker: LocalQwen) async throws -> Bool {
        let t = DispatchTime.now().uptimeNanoseconds
        let scores = await worker.spellingScores(after: sample.context, candidates: [], timeout: .milliseconds(75))
        let ranker = scores.isEmpty ? nil : await SpellingRanker.prepare(scores: scores, lexicon: engine.lexicon)
        let elapsed = DispatchTime.now().uptimeNanoseconds - t
        print("time", "model", "response", elapsed, separator: "\t")
        for (code, groups) in sample.tasks {
            let count = code.utf8.count
            var arrivals = [count: ["off"], 0: ["cached"]]
            for interval in [20, 40, 80] {
                let first = Int(elapsed) / (interval * 1_000_000) + 1
                arrivals[scores.isEmpty ? count : min(count, first), default: []].append("\(interval)ms")
            }
            // Alternate the matched arms to balance cache and frequency effects.
            let pair = index.isMultiple(of: 2) ? [count, 0] : [0, count]
            for start in pair + arrivals.keys.filter({ $0 != count && $0 != 0 }).sorted() {
                let trial = type(code, after: sample.context, ranker: ranker, start: start)
                for arm in arrivals[start]! {
                    if arm == "off" || arm == "cached" { trial.reportTime(arm, groups[0]) }
                    trial.reportRank(arm, index, groups, sample.target, count)
                }
            }
        }
        if scores.isEmpty { try await Task.sleep(for: .milliseconds(75)) }
        return !scores.isEmpty
    }

    // Separate stress probe. Issue a real request and type a burst on the
    // main actor before awaiting its result. Never block a keystroke on Qwen.
    func overlap(_ sample: Example, index: Int, worker: LocalQwen) async throws {
        func burst(_ arm: String) {
            for (code, groups) in sample.tasks {
                type(code, after: sample.context).reportTime(arm, groups[0])
            }
        }
        if index.isMultiple(of: 2) { burst("idle") }
        let task = Task { await worker.spellingScores(after: sample.context, candidates: [], timeout: .milliseconds(75)) }
        try await Task.sleep(for: .milliseconds(1))
        burst("outstanding")
        if await task.value.isEmpty { try await Task.sleep(for: .milliseconds(75)) }
        if !index.isMultiple(of: 2) { burst("idle") }
    }
    #endif

    static func main() async throws {
        let replay = try SpellingReplay()
        defer {
            replay.engine.flushAdaptation()
            replay.engine.flushPersonalization()
            replay.learning?.flush()
            replay.engine.continuationMemory?.flush()
        }
        var samples = [Example]()
        while let line = readLine() { samples.append(Example(line)) }
        for sample in samples.prefix(8) {
            for (code, _) in sample.tasks { _ = replay.type(code, after: sample.context) }
        }
        #if BASELINE
        for (index, sample) in samples.enumerated() {
            for (code, groups) in sample.tasks {
                let trial = replay.type(code, after: sample.context)
                trial.reportTime("original", groups[0])
                trial.reportRank("original", index, groups, sample.target, code.utf8.count)
            }
            replay.learn(sample)
        }
        #else
        let worker = LocalQwen(directory: URL(filePath: CommandLine.arguments[4], directoryHint: .isDirectory))
        defer { worker.stop() }
        let start = ContinuousClock.now
        guard worker.isAvailable else { throw CocoaError(.fileNoSuchFile) }
        worker.prewarm()
        while !worker.isReady && ContinuousClock.now < start + .seconds(60) {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard worker.isReady else { throw CocoaError(.executableLoad) }
        let warmup = start.duration(to: .now)
        var accepted = 0
        for (index, sample) in samples.enumerated() {
            if try await replay.compare(sample, index: index, worker: worker) { accepted += 1 }
            replay.learn(sample)
        }
        print("model", "warmup", warmup, "nonempty", accepted, "total", samples.count, separator: "\t")
        guard accepted > 0 else { throw CocoaError(.fileReadCorruptFile) }
        for (index, sample) in samples.prefix(Int(CommandLine.arguments[5])!).enumerated() {
            try await replay.overlap(sample, index: index, worker: worker)
        }
        #endif
    }
}
