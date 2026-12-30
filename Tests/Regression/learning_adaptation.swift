// Compile alongside one version of LearningStore.swift. No application
// settings are opened. Score each prediction before the matching commit.
import Foundation

@main
struct LearningAdaptation {
    static func main() {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func score(_ label: String, choices: [String]) {
            let store = LearningStore(url: root.appending(path: UUID().uuidString))
            var hits = 0
            for word in choices {
                if word == store.preferred(for: "ni") { hits += 1 }
                store.record(input: "ni", text: word)
            }
            store.clear()
            print(label, choices.count, hits, separator: "\t")
        }
        for period in [10, 50] {
            score("switch-\(period)", choices: (0..<1000).map { ($0 / period).isMultiple(of: 2) ? "拟" : "你" })
        }
        score("single", choices: (0..<1000).map { $0 % 10 == 5 ? "拟" : "你" })
        score("pairs", choices: (0..<1000).map { (5...6).contains($0 % 20) ? "拟" : "你" })
        var rng: UInt64 = 42
        score("random10", choices: (0..<10_000).map { _ in
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return rng >> 32 < 429_496_730 ? "拟" : "你"
        })
    }
}
