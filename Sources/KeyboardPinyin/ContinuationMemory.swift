import CryptoKit
import Foundation
import OSLog
import Synchronization

/// Optional local continuation cache. The caller decides which commits are eligible.
/// Histories are salted digests. The selected short words are stored in clear text.
public final class ContinuationMemory: Sendable {
    static let capacity = 16_384
    private static let choicesPerKey = 4

    fileprivate struct Choice: Codable, Sendable {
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

    fileprivate struct Snapshot: Codable, Sendable {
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

        mutating func record(_ text: String, keys: [String]) {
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
        }

        func predictions(after context: String, baseline: [String], topics: [UInt64: Topic],
                         protectedPrefix: inout Int) -> [String] {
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
                    var evidence = choice.strength(at: step)
                    // A repeated, unambiguous long context can recover an old
                    // word below the first slot. Never extend a partial match,
                    // a contested history, or the lifetime of single-use words.
                    if depth == 0, keys.count >= 3, ranked.count == 1,
                       choice.directEvidence >= 2.8, choice.direct {
                        let aged = choice.directEvidence * exp2(-Double(step - choice.step) / 2048)
                        evidence = max(evidence, min(0.85, aged))
                    }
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
                    // Evidence still counts when the generic engine happened
                    // to put the user's established choice in this slot.
                    protectedPrefix = max(protectedPrefix, position + 1)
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
                    let position = promote ? 0 : max(1, best.rank - 2)
                    protectedPrefix = max(protectedPrefix, position + 1)
                    result.insert(text, at: position)
                }
            }
            return result
        }

        static func load(_ url: URL) -> Self? {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  let bytes = attrs[.size] as? Int, bytes <= 16_000_000,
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

    /// A derived word prior. Reuse only direct observations in the existing
    /// confirmation store, never its overlapping one-to-three-character suffix
    /// copies. No new text, counter or list is serialized.
    struct Familiar: Sendable {
        private struct Hit: Sendable {
            let last: Int
            let strength: Double
            func weight(at step: Int) -> Double {
                strength * exp2(-Double(step - last) / 256)
            }
        }
        private var hits = [UInt64: Hit]()
        private var filter = TermFilter()
        private var step = 0
        var isEmpty: Bool { hits.isEmpty }

        fileprivate mutating func forget(_ key: UInt64) {
            hits[key] = nil
        }

        fileprivate mutating func observe(_ word: String, at now: Int, support: Double = 1) {
            step = now
            guard support > 0, word.utf8.count >= 6, !Topic.excluded.contains(word) else { return }
            let key = AssociationModel.history(word)
            guard key > 65535 else { return }
            let revised = (hits[key]?.weight(at: now) ?? 0) + support
            hits[key] = Hit(last: now, strength: min(10, revised))
            filter.insert(key)
            trimIfNeeded()
        }

        private mutating func trimIfNeeded() {
            if hits.count > 320 {
                let keep = hits.sorted {
                    let a = $0.value.weight(at: step), b = $1.value.weight(at: step)
                    return a != b ? a > b : $0.key < $1.key
                }.prefix(256)
                hits = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
                filter = TermFilter()
                for key in hits.keys { filter.insert(key) }
            }
        }

        fileprivate mutating func restore(_ snapshot: Snapshot) {
            step = snapshot.step
            for row in snapshot.histories.values {
                for item in row where item.directEvidence > 0 && step - item.step <= 1024 {
                    let value = item.directEvidence * item.decay(at: step)
                    guard value >= 0.12, item.text.utf8.count >= 6, !Topic.excluded.contains(item.text) else { continue }
                    let key = AssociationModel.history(item.text)
                    guard key > 65535 else { continue }
                    let old = hits[key]
                    let last = max(old?.last ?? 0, item.step)
                    let total = min(10, (old?.weight(at: last) ?? 0) + item.directEvidence * item.decay(at: last))
                    hits[key] = Hit(last: last, strength: total)
                    filter.insert(key)
                }
            }
            trimIfNeeded()
        }

        func strength(_ key: UInt64) -> Float {
            guard filter.mayContain(key), let hit = hits[key], step - hit.last <= 1024 else { return 0 }
            return Float(hit.weight(at: step))
        }

        /// A single recent confirmation can help discovery. Require another
        /// observation before giving the larger repeated-word bonus.
        func boost(_ key: UInt64, mentioned: Bool) -> Float {
            let value = strength(key)
            guard value > 0.25 else { return 0 }
            return min(2.65, log1pf(value) * (value < 1.35 ? 0.90 : 1.25) + (mentioned ? 0.58 : 0))
        }

        func keys(length: Int) -> Set<UInt64> {
            Set(hits.keys.filter { (4 - ($0.leadingZeroBitCount >> 4)) == length && strength($0) > 0.42 })
        }
    }

    /// The owner requests this view only with both learning permissions.
    func familiarWords() -> Familiar {
        state.withLock { current in
            if let profile = current.familiar { return profile }
            var profile = Familiar()
            profile.restore(current.snapshot)
            current.familiar = profile
            return profile
        }
    }

    func dropFamiliarWords() { state.withLock { $0.familiar = nil } }

    // Capture just the affected buckets, including any evictions at capacity.
    // The receipt is valid for a single confirmation and never goes to disk.
    fileprivate struct Receipt {
        var histories: [(String, [Choice]?)]
        var topics: [(UInt64, Topic?)]
        let familiar: Familiar?
    }

    private struct State: Sendable {
        var snapshot: Snapshot
        private var evictions = MemoryEvictions()

        init(snapshot: Snapshot) {
            self.snapshot = snapshot
            for (key, row) in snapshot.histories {
                evictions.update(key, priority: UInt64(row[0].step))
            }
        }

        mutating func record(_ text: String, keys: [String], undo: inout Receipt?) {
            snapshot.record(text, keys: keys)
            for key in keys { evictions.update(key, priority: UInt64(snapshot.step)) }
            while snapshot.histories.count > capacity, let oldest = evictions.oldest {
                undo?.histories.append((oldest, snapshot.histories[oldest]))
                restore(oldest, row: nil)
            }
        }

        mutating func restore(_ key: String, row: [Choice]?) {
            snapshot.histories[key] = row
            evictions.update(key, priority: row.map { UInt64($0[0].step) })
        }

        var familiar: Familiar?
        var lastChange: UUID?
        var dirty = false
        var topics: [UInt64: Topic] = [:]

        mutating func noteTopic(_ text: String, undo: inout Receipt?) {
            guard text.unicodeScalars.count >= 2, !Topic.excluded.contains(text) else { return }
            let key = AssociationModel.history(text)
            guard key > 65535 else { return }
            topics[key] = Topic(last: snapshot.step, previous: topics[key]?.last)
            if topics.count > Topic.window {
                let now = snapshot.step
                topics = topics.filter { key, value in
                    guard now - value.last >= Topic.window else { return true }
                    undo?.topics.append((key, value))
                    return false
                }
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
        _ = learn(after: context, text: text, reversible: false)
    }

    /// Retain only the affected suffix buckets and topic. The receipt is
    /// short lived, never serialized and invalidated on clear or a later edit.
    func learn(after context: String, text: String, reversible: Bool) -> (() -> Void)? {
        guard Self.validWord(text) else { return nil }
        let change = reversible ? UUID() : nil
        let term = AssociationModel.history(text)
        let mutation = state.withLock { state -> (Receipt?, Int?)? in
            let keys = state.snapshot.keys(for: context)
            guard !keys.isEmpty else { return nil }
            var undo = reversible ? Receipt(histories: keys.map { ($0, state.snapshot.histories[$0]) },
                                            topics: [(term, state.topics[term])], familiar: state.familiar) : nil
            state.lastChange = change
            state.record(text, keys: keys, undo: &undo)
            state.familiar?.observe(text, at: state.snapshot.step)
            state.noteTopic(text, undo: &undo)
            let save = url != nil && !state.dirty
            if save { state.dirty = true }
            return (undo, save ? state.snapshot.step : nil)
        }
        guard let (undo, step) = mutation else { return nil }
        if let step { scheduleSave(observed: step) }
        guard let change, let undo else { return nil }
        return { [weak self] in
            guard let self else { return }
            let save = state.withLock { state in
                guard state.lastChange == change else { return false }
                state.lastChange = nil
                state.snapshot.step -= 1
                for (key, row) in undo.histories { state.restore(key, row: row) }
                for (key, topic) in undo.topics { state.topics[key] = topic }
                if state.familiar != nil { state.familiar = undo.familiar }
                state.dirty = self.url != nil
                return state.dirty
            }
            if save { writer.async { self.saveIfNeeded() } }
        }
    }

    public func predictions(after context: String, baseline: [String], limit: Int) -> [String] {
        var protection = 0
        return predictions(after: context, baseline: baseline, limit: limit, protectedPrefix: &protection)
    }

    func predictions(after context: String, baseline: [String], limit: Int, protectedPrefix: inout Int) -> [String] {
        guard limit > 0 else { return [] }
        let current = state.withLock { $0 }
        let ranked = current.snapshot.predictions(after: context, baseline: baseline, topics: current.topics,
                                                  protectedPrefix: &protectedPrefix)
        return Array(ranked.prefix(limit))
    }

    /// A word confirmed using full Pinyin can guide the next abbreviation.
    /// Only rerank verified readings in this group. An unrelated frequent
    /// continuation cannot take a slot or suppress a same-code preference.
    @discardableResult
    func prioritize(_ row: inout [String], after context: String) -> Bool {
        guard row.count > 1, context.unicodeScalars.dropFirst().first != nil else { return false }
        let snapshot = state.withLock { $0.snapshot }
        guard !snapshot.histories.isEmpty, let key = snapshot.keys(for: context, limit: 1).first,
              let choices = snapshot.histories[key] else { return false }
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
        guard best >= 1.8, best > rival * 1.15 else { return false }
        if winner > 0 { row.insert(row.remove(at: winner), at: 0) }
        return true
    }

    func forget(_ text: String) {
        let save = state.withLock { state in
            state.lastChange = nil
            guard Self.validWord(text) else { return false }
            let term = AssociationModel.history(text)
            state.topics[term] = nil
            state.familiar?.forget(term)
            // Each confirmation can also be stored under several shorter
            // suffixes. All of them must lose the word, including backoffs.
            var changed = false
            for (key, row) in state.snapshot.histories where row.contains(where: { $0.text == text }) {
                let remaining = row.filter { $0.text != text }
                state.restore(key, row: remaining.isEmpty ? nil : remaining)
                changed = true
            }
            guard changed, url != nil else { return false }
            state.dirty = true
            return true
        }
        if save { writer.async { self.saveIfNeeded() } }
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
