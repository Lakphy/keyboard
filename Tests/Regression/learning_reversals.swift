// Compile alongside either version of LearningStore.swift, like learning_adaptation.swift.
// Mix temporary exceptions with changes of habit. The period is measured in
// intentional selections for this spelling, and zero means a stable preference.
import Foundation

@main
struct LearningReversals {
    static func main() {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        print("switch_period\tsamples\thits")
        let seeds = 121...140
        let count = 4_000
        for period in [0, 25, 50, 200, 2_000] {
            var hits = 0
            for seed in seeds {
                var rng = UInt64(seed)
                let store = LearningStore(url: root.appending(path: UUID().uuidString))
                for i in 0..<count {
                    // Use the same exception positions for every period and build.
                    rng = rng &* 6364136223846793005 &+ 1442695040888963407
                    let exception = rng >> 32 < 429_496_730
                    let switched = period > 0 && !(i / period).isMultiple(of: 2)
                    let expected = switched != exception ? "拟" : "你"
                    if store.preferred(for: "ni") == expected { hits += 1 }
                    store.record(input: "ni", text: expected)
                }
                store.clear()
            }
            print(period, seeds.count * count, hits, separator: "\t")
        }
    }
}
