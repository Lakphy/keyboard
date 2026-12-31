import Foundation
import KeyboardCore

/// Fast, process-local logistic updates. Only an independently enabled
/// topic store can retain compressed aggregates across app launches.
final class OnlineAdaptation {
    private struct Profile {
        var weights = [Float](repeating: 0, count: 256)
        var last: Int
        var seen = 0

        func score(_ x: [Float], at time: Int) -> Float {
            var value: Float = 0
            for i in x.indices { value += x[i] * weights[i] }
            return value * exp2f(Float(last - time) / 192)
        }
    }

    private let topics: TopicProfiles

    init(url: URL? = nil, model: ContextModel? = nil, today: @escaping () -> Int = TopicProfiles.day) {
        topics = TopicProfiles(url: url?.isFileURL == true ? url : nil, model: model, today: today)
    }

    func flush() { topics.flush() }

    func forget(_ text: String) {
        profiles[text.hashValue] = nil
        topics.forget(text)
    }

    func clear() throws {
        clock += 1
        profiles.removeAll()
        try topics.clear()
    }

    static func remove(at url: URL) throws { try TopicProfileFile(url: url).clear() }

    private var clock = 0
    private var profiles = [Int: Profile]()
    var count: Int { profiles.count }

    // Semantic channels come from the trained input embeddings. Local bigrams
    // add specificity to contexts with shared syntax or unknown characters.
    private func features(_ text: String, _ model: ContextModel?) -> [Float]? {
        var x = [Float](repeating: 0, count: 256)
        var last = 0, count = 0
        for char in text.unicodeScalars.suffix(24).reversed() {
            guard (0x4e00..<0xa000).contains(char.value) else { break }
            let scalar = Int(char.value)
            let weight = count < 8 ? Float(1) : 0.6
            if let model, model.id(UInt16(scalar)) > 0 {
                let e = model.embedding(model.id(UInt16(scalar)), component: 0)
                for i in 0..<96 { x[i] += e[i / 8][i % 8] * weight }
            }
            if last != 0 {
                let token = (scalar << 16) | last
                let key = UInt(truncatingIfNeeded: token.hashValue)
                x[96 + Int(key % 160)] += (key & 256 == 0 ? 1 : -1) * weight
            }
            last = scalar
            count += 1
        }
        guard count >= 2 else { return nil }
        for range in [0..<96, 96..<256] {
            let norm = sqrtf(range.reduce(Float(0)) { $0 + x[$1] * x[$1] })
            guard norm.isFinite else { return nil }
            guard norm > 0 else { continue }
            let scale = (model == nil ? 1 : sqrtf(0.5)) / norm
            for i in range { x[i] *= scale }
        }
        return x
    }

    func learn(text: String, after context: String, model: ContextModel? = nil) -> (() -> Void)? {
        guard (2...6).contains(text.utf16.count),
              text.unicodeScalars.allSatisfy({ (0x4e00..<0xa000).contains($0.value) }),
              let x = features(context, model) else { return nil }
        let key = text.hashValue
        let old = profiles[key]
        clock += 1
        let stamp = clock
        let revision = topics.deletionRevision
        var p = old ?? Profile(last: stamp)
        let decay = exp2f(Float(p.last - stamp) / 192)
        let delta = 2.0 / (1 + expf(p.score(x, at: stamp)))
        for i in x.indices { p.weights[i] = p.weights[i] * decay + x[i] * delta }
        p.seen += 1
        p.last = stamp
        let removed = old == nil && profiles.count >= 256 ? profiles.min { $0.value.last < $1.value.last } : nil
        if let removed { profiles[removed.key] = nil }
        profiles[key] = p
        let reverse = topics.learn(text: text, after: context, features: x, evict: removed?.key)
        return { [weak self] in
            guard let self, self.clock == stamp, self.profiles[key]?.last == stamp,
                  self.topics.deletionRevision == revision else { return }
            reverse?()
            self.profiles[key] = old
            if let removed { self.profiles[removed.key] = removed.value }
        }
    }

    private func boost(_ text: String, _ x: [Float]) -> Float {
        guard let profile = profiles[text.hashValue], profile.seen >= 2 else { return 0 }
        return min(3.5, max(0, (profile.score(x, at: clock) - 0.72) * 2.8))
    }

    private var hasSignal: Bool { !profiles.isEmpty || topics.count > 0 }

    /// Score only words independently retrieved from dictionary/model output.
    /// The persistent store never needs reversible keys or a list of user words.
    func topicScores(for words: [String], after context: String, model: ContextModel?) -> [String: Float] {
        guard topics.count > 0, !words.isEmpty, let x = features(context, model),
              let weights = topics.boosts(for: words, after: context, features: x) else { return [:] }
        var result = [String: Float]()
        for (word, weight) in zip(words, weights) where weight > 0 {
            result[word] = weight
        }
        return result
    }

    func rerank(_ words: inout [String], after context: String, model: ContextModel? = nil) {
        guard words.count >= 2, hasSignal, let x = features(context, model) else { return }
        let long = topics.boosts(for: words, after: context, features: x)
        let scores = words.indices.map { max(boost(words[$0], x), long?[$0] ?? 0) - Float($0) }
        words = words.indices.sorted { scores[$0] > scores[$1] }.map { words[$0] }
    }

    func rerank(_ row: inout [Candidate], length: Int, after context: String, model: ContextModel? = nil) {
        guard row.count >= 2, hasSignal, let top = row.first,
              top.consumed == length, !top.isSupplementary,
              let x = features(context, model) else { return }
        // A strong match in the independently verified dictionary tail may
        // rescue one familiar term. Never displace the first four slots or
        // move incomplete/supplementary candidates from their positions.
        let eligible = row.indices.prefix(topics.hasArchive ? 32 : 9).filter {
            row[$0].consumed == length && !row[$0].isSupplementary && row[$0].text.utf16.count == top.text.utf16.count
        }
        let long = topics.boosts(for: eligible.map { row[$0].text }, after: context, features: x)
        let indexes = eligible.prefix { $0 < 9 }
        let scores = indexes.enumerated().map { slot, i in
            max(boost(row[i].text, x), long?[slot] ?? 0) - Float(i)
        }
        let ordered = scores.indices.sorted { scores[$0] > scores[$1] }.map { row[indexes[$0]] }
        for (i, item) in zip(indexes, ordered) { row[i] = item }
        guard let long, let position = indexes.firstIndex(where: { $0 >= 4 }) else { return }
        var winner: Int?
        for i in indexes.count..<eligible.count where long[i] >= 2.3 {
            if long[i] > (winner.map { long[$0] } ?? 0) { winner = i }
        }
        if let winner {
            let term = row[eligible[winner]]
            for i in stride(from: winner, to: position, by: -1) {
                row[eligible[i]] = row[eligible[i - 1]]
            }
            row[eligible[position]] = term
        }
    }
}
