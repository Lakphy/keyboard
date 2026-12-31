import Foundation
import KeyboardPinyin

/// Run against public held-out rows only. Each line has context and next word
/// separated by a tab. Any previously exported candidates are ignored.
/// The label is used only for evaluation. No user profile or IMK client opens.
@main struct CompareContinuations {
    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 3 else { throw CocoaError(.fileReadInvalidFileName) }
        let root = URL(filePath: args[1], directoryHint: .isDirectory)
        let engine = PinyinEngine(lexicon: try Lexicon(url: root.appending(path: "pinyin.kbd")))
        engine.languageModel = try AssociationModel(url: root.appending(path: "contexts.kbl"))
        guard engine.loadContextModel(in: root), engine.hasWordMixer else { throw CocoaError(.fileReadCorruptFile) }
        let worker = LocalQwenProcess(URL(filePath: args[2], directoryHint: .isDirectory))
        defer { worker.stop() }
        guard await worker.start() else { throw CocoaError(.executableLoad) }

        var cases = 0, accepted = 0, protected = 0, changed = 0
        var times = [Double]()
        let limits = [1, 5, 9]
        var builtin = [0, 0, 0], old = builtin, new = builtin, gained = builtin, lost = builtin
        while let line = readLine() {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 2, !fields[0].isEmpty, !fields[1].isEmpty else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let context = String(fields[0])
            let baseline = engine.predictions(after: context, limit: 9)
            let prefix = engine.protectedContinuationPrefix
            if prefix > 0 { protected += 1 }
            let words = baseline.filter { $0.unicodeScalars.first?.properties.isIdeographic == true }
            let symbols = baseline.filter { $0.unicodeScalars.first?.properties.isIdeographic != true }
            func presented(_ row: [String]) -> [String] {
                guard !row.isEmpty else { return baseline }
                var result = row
                result.insert(contentsOf: symbols, at: 1)
                return Array(result.prefix(9))
            }
            var previous = baseline, current = baseline
            if !words.isEmpty, words.first == baseline.first, let row = LocalQwenRow(context: context, candidates: words) {
                // Both policies use the identical model response, including
                // shared timeouts. Time production parsing, then replay v19.
                let start = ContinuousClock.now
                let deadline = start + .milliseconds(60)
                guard let response = await worker.score(row.line, until: deadline) else { throw CocoaError(.executableLoad) }
                let result = row.forecast(response, protectedPrefix: prefix)
                let end = ContinuousClock.now
                let duration = start.duration(to: end).components
                times.append(Double(duration.seconds) * 1e3 + Double(duration.attoseconds) * 1e-15)
                if !result.words.isEmpty, end < deadline {
                    accepted += 1
                    current = presented(result.words)
                    let legacy = row.merge(response, protectedPrefix: 2)
                    previous = presented(legacy)
                    precondition(previous.first == baseline.first && Set(legacy) == Set(result.words))
                    precondition(prefix == 0 || current.first == previous.first)
                } else {
                    try await Task.sleep(for: .milliseconds(155))
                }
            }
            cases += 1
            if previous.first != current.first { changed += 1 }
            let target = String(fields[1])
            for (i, k) in limits.enumerated() {
                let a = previous.prefix(k).contains(target)
                let b = current.prefix(k).contains(target)
                if baseline.prefix(k).contains(target) { builtin[i] += 1 }
                if a { old[i] += 1 }
                if b { new[i] += 1 }
                if b && !a { gained[i] += 1 }
                if a && !b { lost[i] += 1 }
            }
        }
        guard !times.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        times.sort()
        print("k\tbuiltin\tprevious\tcurrent\tgained\tlost\tcases\trequested\taccepted\tprotected\tchanged_head\tp50_ms\tp95_ms\tp99_ms")
        for (i, k) in limits.enumerated() {
            print(k, builtin[i], old[i], new[i], gained[i], lost[i], cases, times.count, accepted, protected, changed,
                  times[times.count/2], times[times.count*95/100], times[times.count*99/100], separator: "\t")
        }
    }
}
