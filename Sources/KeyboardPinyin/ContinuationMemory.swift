import CryptoKit
import Foundation
import OSLog
import Synchronization

/// Optional local continuation cache. The caller decides which commits are eligible.
/// Histories are salted digests. The selected short words are stored in clear text.
public final class ContinuationMemory: Sendable {
    private static let capacity = 2_048
    private static let choicesPerKey = 4

    private struct Choice: Codable, Sendable {
        let text: String
        let weight: Double
        let step: Int
        let direct: Bool
        let directWeight: Double?

        // Older files only identified the most recent match. Its total
        // weight can include observations of many longer contexts.
        var directEvidence: Double { directWeight ?? (direct ? 1 : 0) }

        // Age by subsequent confirmations, never by queries or time away.
        func decay(at now: Int) -> Double { exp2(-Double(now - step) / 256) }

        func strength(at now: Int) -> Double {
            weight * decay(at: now)
        }

        func encode(to encoder: Encoder) throws {
            var data = encoder.container(keyedBy: CodingKeys.self)
            try data.encode(text, forKey: .text)
            try data.encode(weight, forKey: .weight)
            try data.encode(direct, forKey: .direct)
            try data.encodeIfPresent(directWeight, forKey: .directWeight)
            // Persist a coarse age, not an ordering of the user's individual commits.
            try data.encode(1 + ((step - 1) / 16) * 16, forKey: .step)
        }
    }

    private struct Snapshot: Codable, Sendable {
        let version: Int
        let salt: String
        var step = 0
        var histories: [String: [Choice]] = [:]

        static func empty() -> Self { Self(version: 1, salt: UUID().uuidString) }

        // Longest history first. No adjacent text from the host document is needed.
        func keys(for context: String, limit: Int = 4) -> [String] {
            let tail = context.unicodeScalars.suffix(4)
            guard !tail.isEmpty, tail.allSatisfy({ $0.properties.isIdeographic }) else { return [] }
            return tail.indices.prefix(limit).map { index in
                let bytes = Data((salt + String(tail[index...])).utf8)
                return Data(SHA256.hash(data: bytes).prefix(16)).base64EncodedString()
            }
        }

        mutating func record(_ text: String, after context: String) -> Bool {
            let keys = keys(for: context)
            guard !keys.isEmpty else { return false }
            step += 1
            for (depth, key) in keys.enumerated() {
                var choices = histories[key] ?? []
                let previous = choices.first { $0.text == text }
                let factor = previous?.decay(at: step) ?? 0
                let total = min(8, (previous?.weight ?? 0) * factor + 1)
                let exact = min(8, (previous?.directEvidence ?? 0) * factor + (depth == 0 ? 1 : 0))
                choices.removeAll { $0.text == text }
                choices.insert(Choice(text: text, weight: total, step: step, direct: depth == 0,
                                      directWeight: exact > 0 ? exact : nil), at: 0)
                if choices.count > choicesPerKey {
                    let now = step
                    // Keep a slot for the newest choice even if alternatives are frequent.
                    if let weakest = choices.indices.dropFirst().min(by: {
                        choices[$0].strength(at: now) < choices[$1].strength(at: now)
                    }) {
                        choices.remove(at: weakest)
                    }
                }
                histories[key] = choices
            }
            if histories.count > capacity {
                // Trim in batches, keeping recently reinforced histories.
                let cutoff = histories.values.map { $0[0].step }.sorted()[capacity / 8 - 1]
                histories = histories.filter { $0.value[0].step > cutoff }
            }
            return true
        }

        func predictions(after context: String, baseline: [String], topics: [UInt64: Topic]) -> [String] {
            let keys = keys(for: context)
            guard !keys.isEmpty else { return baseline }
            var result = baseline
            var used = Set<String>()
            var slot = 1
            for (depth, key) in keys.enumerated() {
                guard let choices = histories[key] else { continue }
                let ranked = choices.sorted {
                    ($0.strength(at: step), $0.step) > ($1.strength(at: step), $1.step)
                }
                for (index, choice) in ranked.enumerated() {
                    let evidence = choice.strength(at: step)
                    // A shared final character alone is a particularly noisy backoff.
                    let exact = depth == 0 && choice.direct
                    if !exact && depth == keys.count - 1 &&
                        (evidence < 1.8 || !baseline.contains(choice.text)) { continue }
                    guard evidence >= 0.25, used.insert(choice.text).inserted else { continue }
                    let rival = ranked.dropFirst().first?.strength(at: step) ?? 0
                    let prior = baseline.firstIndex(of: choice.text)
                    // One very recent, unopposed choice is useful after a
                    // full four-character match. A shorter history also
                    // needs independent support near the head of the row.
                    let specific = keys.count == 4 && (prior != nil || !Topic.excluded.contains(choice.text))
                    let corroborated = evidence >= 0.96 && rival < 0.5 &&
                        (specific || (keys.count >= 2 && prior == 1))
                    if exact && index == 0 && (evidence >= 1.8 || corroborated) && evidence > 1.15 * rival {
                        slot = 0
                    }
                    let position = min(slot, result.firstIndex(of: choice.text) ?? result.count)
                    result.removeAll { $0 == choice.text }
                    result.insert(choice.text, at: position)
                    // Leave room for the static model. Never replace the whole row.
                    slot = 3
                    if used.count == 2 { return result }
                }
            }
            // Unseen history: one topical tie-break only, never introduce new text.
            if used.isEmpty, !topics.isEmpty {
                var best: (rank: Int, previous: Int)?
                for rank in result.indices.prefix(6).dropFirst() {
                    guard let topic = topics[AssociationModel.history(result[rank])], let previous = topic.previous,
                          (step - previous < Topic.window), previous > (best?.previous ?? 0) else { continue }
                    best = (rank, previous)
                }
                if let best {
                    let text = result.remove(at: best.rank)
                    let recent = step - best.previous < Topic.window / 4
                    let established = topics[AssociationModel.history(result[0])] != nil
                    let promote = best.rank == 1 && recent && !established
                    result.insert(text, at: promote ? 0 : max(1, best.rank - 2))
                }
            }
            return result
        }

        static func load(_ url: URL) -> Self? {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  let bytes = attrs[.size] as? Int, bytes <= 2_000_000,
                  let data = try? Data(contentsOf: url),
                  let saved = try? JSONDecoder().decode(Self.self, from: data),
                  saved.version == 1, UUID(uuidString: saved.salt) != nil,
                  (0...Int.max / 2).contains(saved.step), saved.histories.count <= capacity,
                  saved.histories.allSatisfy({ key, choices in
                      key.utf8.count == 24 && Data(base64Encoded: key)?.count == 16
                      && (1...choicesPerKey).contains(choices.count)
                      && choices.allSatisfy {
                          validWord($0.text) && (1...8).contains($0.weight)
                              && (0...$0.weight).contains($0.directEvidence) && $0.step > 0 && $0.step <= saved.step
                      }
                  }) else { return nil }
            return saved
        }
    }

    // This short-lived cache is intentionally absent from the disk snapshot.
    fileprivate struct Topic: Sendable {
        static let window = 64
        static let excluded: Set<String> = Set("""
        我们 你们 他们 她们 它们 自己 这个 那个 这些 那些 这里 那里 哪里 什么 怎么 为什么 怎样
        这样 那样 这么 那么 一些 一个 一下 一点 现在 时候 今天 明天 已经 还是 就是 只是 不是 没有
        可以 可能 应该 能够 必须 要是 如果 因为 所以 虽然 但是 而且 或者 还有 然后 不过 其实 真的
        觉得 知道 不知道 比较 一直 特别 非常 当然 对于 随着 关于 为了 密码 口令 验证码 身份证 号码
        """.split(whereSeparator: \.isWhitespace).map(String.init))
        let last: Int
        let previous: Int?
    }

    /// Only boost a word already supported by a language model row. No
    /// cache-only suggestions for a history with no shared suffix.
    struct RecentWords: Sendable {
        fileprivate let topics: [UInt64: Topic]
        fileprivate let step: Int

        func boost(_ word: UInt64) -> Double {
            guard let topic = topics[word] else { return 0 }
            let age = step - topic.last
            guard age < Topic.window else { return 0 }
            let repeated = topic.previous.map { step - $0 < Topic.window } ?? false
            return (repeated ? 0.14 : 0.075) / (1 + Double(age) / 16)
        }
    }

    func recentWords() -> RecentWords? {
        state.withLock { current in
            current.topics.isEmpty ? nil : RecentWords(topics: current.topics, step: current.snapshot.step)
        }
    }

    private struct State: Sendable {
        var snapshot: Snapshot
        var dirty = false
        var topics: [UInt64: Topic] = [:]

        mutating func noteTopic(_ text: String) {
            guard text.unicodeScalars.count >= 2, !Topic.excluded.contains(text) else { return }
            let key = AssociationModel.history(text)
            guard key > 65535 else { return }
            topics[key] = Topic(last: snapshot.step, previous: topics[key]?.last)
            if topics.count > Topic.window {
                let now = snapshot.step
                topics = topics.filter { now - $0.value.last < Topic.window }
            }
        }
    }
    private let state: Mutex<State>
    private let url: URL?
    private let writer = DispatchQueue(label: "org.lakphy.keyboard.continuations", qos: .utility)

    /// Omit the file URL to keep all learning in memory.
    public init(url: URL? = nil) {
        let local = url?.isFileURL == true ? url : nil
        self.url = local
        state = Mutex(State(snapshot: local.flatMap(Snapshot.load) ?? .empty()))
    }

    private static func validWord(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.prefix(5).count <= 4
            && text.unicodeScalars.allSatisfy { $0.properties.isIdeographic }
    }

    public func record(after context: String, text: String) {
        guard Self.validWord(text) else { return }
        let step = state.withLock { state -> Int? in
            guard state.snapshot.record(text, after: context) else { return nil }
            state.noteTopic(text)
            guard url != nil, !state.dirty else { return nil }
            state.dirty = true
            return state.snapshot.step
        }
        if let step { scheduleSave(observed: step) }
    }

    public func predictions(after context: String, baseline: [String], limit: Int) -> [String] {
        guard limit > 0 else { return [] }
        let current = state.withLock { $0 }
        let ranked = current.snapshot.predictions(after: context, baseline: baseline, topics: current.topics)
        return Array(ranked.prefix(limit))
    }

    /// A word confirmed using full Pinyin can guide the next abbreviation.
    /// Only rerank verified readings in this group. An unrelated frequent
    /// continuation cannot take a slot or suppress a same-code preference.
    func prioritize(_ row: inout [String], after context: String) {
        guard row.count > 1, context.unicodeScalars.dropFirst().first != nil else { return }
        let snapshot = state.withLock { $0.snapshot }
        guard !snapshot.histories.isEmpty, let key = snapshot.keys(for: context, limit: 1).first,
              let choices = snapshot.histories[key] else { return }
        var best = 0.0, rival = 0.0, winner = 0
        for choice in choices where choice.directEvidence > 0 {
            guard let i = row.firstIndex(of: choice.text) else { continue }
            let value = choice.directEvidence * choice.decay(at: snapshot.step)
            if value > best {
                rival = best
                best = value
                winner = i
            } else {
                rival = max(rival, value)
            }
        }
        guard winner > 0, best >= 1.8, best > rival * 1.15 else { return }
        row.insert(row.remove(at: winner), at: 0)
    }

    public func clear() {
        writer.sync {
            state.withLock { $0 = State(snapshot: .empty()) }
            guard let url,
                  let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attrs[.type] as? FileAttributeType == .typeRegular else { return }
            do { try FileManager.default.removeItem(at: url) }
            catch { Logger(subsystem: "org.lakphy.inputmethod.keyboard", category: "learning").error("keyboard未能删除个人续词文件") }
        }
    }

    public func flush() {
        guard url != nil else { return }
        writer.sync { saveIfNeeded() }
    }

    // Wait for a pause, with a four-second cap during continuous typing.
    // The snapshot is taken on the writer queue only when actually needed.
    private func scheduleSave(observed: Int, remaining: Int = 7) {
        writer.asyncAfter(deadline: .now() + .milliseconds(500)) {
            guard let current = self.state.withLock({ $0.dirty ? $0.snapshot.step : nil }) else { return }
            if current != observed && remaining > 0 {
                self.scheduleSave(observed: current, remaining: remaining - 1)
            } else {
                self.saveIfNeeded()
            }
        }
    }

    private func saveIfNeeded() {
        guard let url, let snapshot = state.withLock({ state -> Snapshot? in
            guard state.dirty else { return nil }
            state.dirty = false
            return state.snapshot
        }) else { return }
        do {
            let files = FileManager.default
            try files.createDirectory(at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            Logger(subsystem: "org.lakphy.inputmethod.keyboard", category: "learning").error("keyboard未能保存个人续词")
        }
    }
}
