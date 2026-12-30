import Foundation

/// Replay offline rows only. Keep the optional per-case indicator table private.
/// No IMK client, session memory or system preference is opened.
@main struct ReplayLocalQwen {
    @MainActor static func main() async throws {
        let realtime = CommandLine.arguments.count == 3
        var events = ""
        let worker = LocalQwen(directory: URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory))
        guard worker.isAvailable else { throw CocoaError(.fileNoSuchFile) }
        defer { worker.stop() }
        let start = ContinuousClock.now
        worker.prewarm()
        while !worker.isReady && ContinuousClock.now < start + .seconds(60) {
            try await Task.sleep(for: .milliseconds(30))
        }
        guard worker.isReady else { throw CocoaError(.executableLoad) }
        let cold = start.duration(to: .now)
        var elapsed: [Double] = []
        var skipped = 0, rejected = 0, late = 0
        var valid = 0, changed = 0, old = [0, 0], gains = old, losses = old
        while let line = readLine() {
            let fields = line.split(separator: "\t")
            precondition(fields.count == 3)
            let target = String(fields[1])
            let row = fields[2].split(separator: " ").map(String.init)
            let eligible = LocalQwenRow(context: String(fields[0]), candidates: row) != nil
            if !eligible { skipped += 1 }
            let stamp = ContinuousClock.now
            let answer = await worker.predict(after: String(fields[0]), candidates: row, timeout: realtime ? .milliseconds(60) : .seconds(1))
            let time = stamp.duration(to: .now)
            let ms = Double(time.components.seconds) * 1e3 + Double(time.components.attoseconds) * 1e-15
            elapsed.append(ms)
            if eligible && answer.isEmpty { rejected += 1 }
            if ms >= (realtime ? 60 : 63) { late += 1 }
            let accepted = !answer.isEmpty && ms < (realtime ? 60 : 63)
            let merged = accepted ? answer : row
            if accepted { valid += 1 }
            if merged != row { changed += 1 }
            if realtime {
                let hits = [row.prefix(5).contains(target), merged.prefix(5).contains(target),
                            row.contains(target), merged.contains(target)]
                events += hits.map { $0 ? "1" : "0" }.joined(separator: "\t") + "\n"
                // The app never sends 1,000 follow-ups during a slow GPU flush.
                if eligible && !accepted { try await Task.sleep(for: .milliseconds(155)) }
            }
            precondition(merged.prefix(2) == row.prefix(2) && Set(merged).count == merged.count)
            for (i, k) in [5, 9].enumerated() {
                let a = row.prefix(k).contains(target)
                let b = merged.prefix(k).contains(target)
                if a { old[i] += 1 }
                if !a && b { gains[i] += 1 }
                if a && !b { losses[i] += 1 }
            }
        }
        if realtime {
            try events.write(toFile: CommandLine.arguments[2], atomically: true, encoding: .utf8)
        }
        elapsed.sort()
        guard !elapsed.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        print("rows\taccepted\tchanged\tskipped\trejected\tlate\tcold_s\tp50_ms\tp95_ms\tp99_ms\ttop5_old\tgain5\tloss5\ttop9_old\tgain9\tloss9")
        print(elapsed.count, valid, changed, skipped, rejected, late, Double(cold.components.seconds) + Double(cold.components.attoseconds) * 1e-18, elapsed[elapsed.count/2], elapsed[elapsed.count*95/100],
              elapsed[elapsed.count*99/100], old[0], gains[0], losses[0], old[1], gains[1], losses[1], separator: "\t")
    }
}
