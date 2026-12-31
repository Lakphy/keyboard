import CryptoKit
import Foundation
import KeyboardCore
import OSLog

/// Bounded, online character-context → word model. Rows are salted independently
/// of the v19 memory. No raw histories, document handles or host identifiers.
final class PersonalModel {
    private struct Item: Codable, Sendable {
        let word: String
        var mass: Double
        var last: Int

        func weight(at step: Int) -> Double { mass * exp2(Double(last - step) / 1024) }

        func encode(to encoder: Encoder) throws {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encode(word, forKey: .word)
            try fields.encode(mass, forKey: .mass)
            // Keep coarse recency for decay without persisting individual event order.
            try fields.encode(last / 16 * 16, forKey: .last)
        }
    }

    private struct Counts: Codable, Sendable {
        var hits = 0
        var misses = 0
        mutating func vote(_ accepted: Bool) {
            if hits + misses >= 32 { hits /= 2; misses /= 2 }
            if accepted { hits += 1 } else { misses += 1 }
        }
        var adjustment: Double {
            guard hits + misses >= 3 else { return 0 }
            return min(0.85, max(-1.2, 0.65 * log(Double(hits + 2) / Double(misses + 2))))
        }
    }

    /// Copy only touched pages for asynchronous writes and single-step undo.
    /// Each page contains at most 64 contexts and each context four alternatives.
    private struct State: Codable, Sendable {
        let version: Int
        let salt: String
        let split: Bool
        var step = 0
        var pages = Array(repeating: [String: [Item]](), count: 128)
        var terms: [DiscoveredTerms.Record] = []
        var edits = Array(repeating: Counts(), count: 5)

        init(split: Bool) {
            self.version = 1
            self.salt = UUID().uuidString
            self.split = split
        }

        var valid: Bool {
            guard version == 1, UUID(uuidString: salt) != nil, (0...Int.max / 2).contains(step),
                  pages.count == 128, edits.count == 5, terms.count <= DiscoveredTerms.capacity,
                  !split || terms.isEmpty, edits.allSatisfy({ (0...32).contains($0.hits) && (0...32).contains($0.misses) })
            else { return false }
            for (index, page) in pages.enumerated() {
                guard page.count <= 64, page.allSatisfy({ key, row in
                    key.utf8.count == 24 && Data(base64Encoded: key)?.count == 16 &&
                    pageIndex(key) == index && (1...4).contains(row.count) &&
                    Set(row.map(\.word)).count == row.count && row.allSatisfy {
                        PersonalModel.valid($0.word) && (-6...12).contains($0.mass) && (0...step).contains($0.last)
                    }
                }) else { return false }
            }
            return true
        }

        func key(_ value: String) -> String {
            Data(SHA256.hash(data: Data((salt + value).utf8)).prefix(16)).base64EncodedString()
        }

        private func pageIndex(_ key: String) -> Int {
            // First two alphabet symbols suffice. Do not use process-random hashValue on disk.
            let b = key.utf8
            return (Int(b[b.startIndex]) * 31 + Int(b[b.index(after: b.startIndex)])) & 127
        }

        func row(_ feature: String) -> [Item] {
            guard step > 0 else { return [] }
            return row(id: key(feature))
        }

        func row(id: String) -> [Item] {
            guard step > 0 else { return [] }
            return pages[pageIndex(id)][id] ?? []
        }

        mutating func forget(_ text: String) -> Bool {
            var changed = false
            // Both accepted and rejected words are retained in these rows.
            // Remove empty rows to keep the snapshot valid on next launch.
            for i in pages.indices {
                for (id, row) in pages[i] where row.contains(where: { $0.word == text }) {
                    let remaining = row.filter { $0.word != text }
                    pages[i][id] = remaining.isEmpty ? nil : remaining
                    changed = true
                }
            }
            return changed
        }

        mutating func observe(_ feature: String, word: String, rejected: String? = nil) {
            let id = key(feature), page = pageIndex(id)
            let row = pages[page][id] ?? []
            if row.isEmpty, pages[page].count >= 64 {
                let victim = pages[page].min { ($0.value[0].last, $0.key) < ($1.value[0].last, $1.key) }
                if let victim { pages[page][victim.key] = nil }
            }
            let now = step
            func updated(_ value: String, delta: Double) -> Item {
                let old = row.first { $0.word == value }?.weight(at: now) ?? 0
                let bounded = delta > 0 ? max(0, old) + delta : min(0, old) + delta
                return Item(word: value, mass: max(-6, min(12, bounded)), last: now)
            }
            // Build the new row once. Both votes see the original weights
            // even if the winner was in the last slot of a full bucket.
            var next = [Item]()
            next.reserveCapacity(min(4, row.count + (rejected == nil ? 1 : 2)))
            next.append(updated(word, delta: 1))
            if let rejected, rejected != word { next.append(updated(rejected, delta: -1)) }
            for item in row where item.word != word && item.word != rejected {
                next.append(item)
                if next.count == 4 { break }
            }
            pages[page][id] = next
        }
    }

    private typealias File = LocalModelFile<State>
    private let lexicon: Lexicon
    let terms: DiscoveredTerms
    private var global: State
    private var local: State?
    private let file: File?
    private let scenarioFile: File?
    private var revision: UInt64 = 0
    private var strikes: [String: (count: Int, step: Int, word: Int)] = [:]
    private var lastDoubleStrike: Int?
    private var cachedContext: ContextEvidence?

    private static func storage(_ directory: URL, split: Bool) -> File {
        let leaf = split ? "personal-scenarios.json" : "personal-model.json"
        return File(url: directory.appending(path: leaf), maxBytes: 6 * 1024 * 1024) { state in
            guard state.step > 0 || !state.terms.isEmpty else { return nil }
            return try JSONEncoder().encode(state)
        }
    }

    /// Unknown, oversized or damaged files are never overwritten by a partially loaded model.
    private static func open(_ directory: URL, split: Bool) -> (State, File?) {
        let disk = storage(directory, split: split)
        do {
            guard let data = try disk.read() else { return (State(split: split), disk) }
            let state = try JSONDecoder().decode(State.self, from: data)
            guard state.valid, state.split == split else { throw File.Failure.invalidFile }
            return (state, disk)
        } catch {
            Logger(subsystem: "org.lakphy.inputmethod.keyboard", category: "learning")
                .error("个人模型文件不可用，暂时只在内存中学习")
            return (State(split: split), nil)
        }
    }

    init(directory: URL, lexicon: Lexicon, scenarios: Bool) {
        self.lexicon = lexicon
        let (shared, writer) = Self.open(directory, split: false)
        global = shared
        file = writer
        terms = DiscoveredTerms(lexicon: lexicon, records: shared.terms)
        global.terms = terms.records
        if scenarios {
            let (partition, separate) = Self.open(directory, split: true)
            local = partition
            scenarioFile = separate
        } else {
            scenarioFile = nil
        }
    }

    static func remove(in directory: URL, scenariosOnly: Bool) throws {
        var failure: Error?
        for split in scenariosOnly ? [true] : [true, false] {
            do { try storage(directory, split: split).clear() }
            catch { failure = error }
        }
        if let failure { throw failure }
    }

    func flush() { file?.flush(); scenarioFile?.flush() }

    func forget(_ text: String) {
        revision &+= 1
        cachedContext = nil
        let word = text.hashValue
        strikes = strikes.filter { $0.value.word != word }
        lastDoubleStrike = strikes.values.filter { $0.count >= 2 }.map(\.step).max()
        let oldRevision = terms.revision
        terms.forget(text)
        if terms.revision != oldRevision { global.terms = terms.records }
        if global.forget(text) || terms.revision != oldRevision { file?.stage(global) }
        if local?.forget(text) == true, let local { scenarioFile?.stage(local) }
    }

    private static func valid(_ text: String) -> Bool {
        (3...18).contains(text.utf8.count) && text.unicodeScalars.allSatisfy { (0x4e00..<0xa000).contains($0.value) }
    }

    // Borrowed only for this call. Neither snapshots nor caches keep this view.
    private struct History {
        private let tail: Substring
        let count: Int

        init(_ context: String) {
            tail = context.suffix(8)
            guard !tail.isEmpty, tail.unicodeScalars.allSatisfy({ (0x4e00..<0xa000).contains($0.value) }) else {
                count = 0
                return
            }
            // Available suffix lengths are 1, 2, 4 and 8 Hanzi.
            let length = tail.utf8.count / 3
            count = length >= 8 ? 4 : length >= 4 ? 3 : length >= 2 ? 2 : 1
        }

        func feature(_ index: Int) -> String { "n/" + tail.suffix(1 << index) }
    }

    private func scene(_ scenario: InputScenario) -> String? {
        local != nil && scenario != .general ? scenario.rawValue + "/" : nil
    }

    private func feedbackKey(input: String?, after context: String, scenario: InputScenario) -> String {
        (scene(scenario) ?? "") + (input ?? "*") + "/" + context.suffix(4)
    }

    func learn(input: String?, text: String, after context: String, rejected: String?,
               scenario: InputScenario, correct: Bool,
               isBlocked: (String) -> Bool = { _ in false }) -> (() -> Void)? {
        revision &+= 1
        guard Self.valid(text) else { terms.reset(); return nil }
        cachedContext = nil
        let code = input.flatMap {
            (2...36).contains($0.utf8.count) && $0.utf8.allSatisfy({ (97...122).contains($0) }) ? $0 : nil
        }
        let loser = rejected.flatMap { Self.valid($0) && $0 != text ? $0 : nil }
        let stamp = revision, previous = global, previousScene = local
        let oldRevision = terms.revision
        let undoTerm = terms.learn(input: input, text: text, context: context, isBlocked: isBlocked)
        if terms.revision != oldRevision { global.terms = terms.records }
        let history = History(context)
        let key = feedbackKey(input: input, after: context, scenario: scenario)
        let strike = global.key(key + "/" + text)
        let oldStrike = strikes.removeValue(forKey: strike)
        global.step += 1
        for i in 0..<history.count {
            global.observe(history.feature(i), word: text, rejected: input == nil && i == history.count - 1 ? loser : nil)
        }
        if let code {
            global.observe("s/" + code, word: text, rejected: loser)
            if correct { observeEdit(code, text: text, rejected: loser) }
        }
        if let prefix = scene(scenario), code != nil || history.count > 0 {
            local?.step += 1
            if let code { local?.observe(prefix + code, word: text, rejected: loser) }
            if history.count > 0 {
                local?.observe(prefix + "*" + context.suffix(2), word: text, rejected: input == nil ? loser : nil)
            }
        }
        let sceneChanged = previousScene?.step != local?.step
        stage(sceneChanged: sceneChanged)
        return { [weak self] in
            guard let self, self.revision == stamp else { return }
            self.revision &+= 1
            self.cachedContext = nil
            undoTerm?()
            self.global = previous
            self.local = previousScene
            // An isolated deletion is ambiguous. Keep only a short-lived, opaque
            // signal for two consecutive reversals in the very same context.
            if self.strikes.count >= 64 {
                self.strikes.removeAll(keepingCapacity: true)
                self.lastDoubleStrike = nil
            }
            let prior = oldStrike.flatMap { previous.step - $0.step < 64 ? $0.count : nil } ?? 0
            self.strikes[strike] = (min(3, prior + 1), previous.step, text.hashValue)
            if prior > 0 { self.lastDoubleStrike = previous.step }
            self.stage(sceneChanged: sceneChanged)
        }
    }

    private func stage(sceneChanged: Bool) {
        file?.stage(global)
        // The very first reversal must also replace a pending or flushed snapshot.
        if sceneChanged, let local { scenarioFile?.stage(local) }
    }
}

private extension Lexicon.Correction.Edit {
    var index: Int {
        switch self {
        case .swap: 0
        case .repeated: 1
        case .extra: 2
        case .neighbor: 3
        case .missing: 4
        }
    }
}

extension PersonalModel {
    private func observeEdit(_ code: String, text: String, rejected: String?) {
        guard Lexicon.correctionLength.contains(code.utf8.count),
              code.utf8.contains(where: { "aeiouv".utf8.contains($0) }) else { return }
        let bytes = Array(code.utf8)
        let direct = lexicon.matches(bytes[...], hash: bytes.reduce(Lexicon.seed, Lexicon.step),
                                     boundaries: 0, limit: 32, isFinal: true)
        // Never label an independently attested spelling as a typo.
        let checkAccepted = !direct.contains { $0.text == text }
        let checkRejected = rejected.flatMap { word in direct.contains { $0.text == word } ? nil : word }
        guard checkAccepted || checkRejected != nil else { return }
        let hits = lexicon.corrections(bytes[...], history: 0, model: nil)
        func vote(_ target: String) {
            var edit: Lexicon.Correction.Edit?
            for hit in hits where hit.text == target {
                if let edit, hit.edit != edit { return }
                edit = hit.edit
            }
            if let edit { global.edits[edit.index].vote(target == text) }
        }
        if checkAccepted { vote(text) }
        if let checkRejected { vote(checkRejected) }
    }

    /// Calibrate only repairs the existing decoder already permits. Never
    /// expand edit distance, override exact dictionary guards or learn raw keys.
    func calibrate(_ hits: inout [Lexicon.Correction]) {
        guard !hits.isEmpty else { return }
        var changed = false
        for i in hits.indices {
            let h = hits[i], delta = global.edits[h.edit.index].adjustment
            guard delta != 0 else { continue }
            hits[i] = .init(text: h.text, edit: h.edit, score: h.score + delta,
                            frequency: h.frequency, offset: h.offset)
            changed = true
        }
        if changed { hits.sort { $0.score > $1.score } }
    }

    private struct Signal {
        var score = 0.0
        var strong = false
        var rejected = false
    }

    /// One context across successive spelling prefixes. Its longest suffix
    /// determines all shorter rows, including the two-character scene row.
    /// Keep only the salted row ID and model outputs, never the typed prefix
    /// or a view into the client's context. Learning and undo invalidate it.
    private struct ContextEvidence {
        let id: String
        let scenario: InputScenario
        let prediction: Bool
        let base: [String: Signal]
        let sceneRow: [Item]
        var withoutSpelling: [String: Signal]?
    }

    /// Interpolate normalized, time-decayed conditional counts. Longer histories
    /// receive more mass. A diffuse row or one short match cannot own first place.
    private func evidence(_ context: String, scenario: InputScenario, input: String?) -> [String: Signal] {
        var signals = [String: Signal]()
        func mix(_ row: [Item], now: Int, scale: Double, specific: Bool, canReject: Bool) {
            guard !row.isEmpty else { return }
            // A page holds at most four alternatives per row. Keep the
            // scalar addition order while avoiding a heap array for weights.
            var weights = SIMD4<Double>.zero
            var total = 0.0
            for i in row.indices {
                weights[i] = row[i].weight(at: now)
                total += max(0, weights[i])
            }
            for i in row.indices {
                let item = row[i], value = weights[i]
                if value < -1.5, canReject { signals[item.word, default: Signal()].rejected = true }
                guard value > 0.18 else { continue }
                let probability = value / (total + 0.75)
                var signal = signals[item.word] ?? Signal()
                signal.score += scale * probability
                if specific && value >= 1.8 && probability >= 0.60 { signal.strong = true }
                signals[item.word] = signal
            }
        }
        let history = History(context)
        let prefix = scene(scenario)
        let spelling = input.map { global.row("s/" + $0) } ?? []
        let sceneSpelling: [Item]
        if let input, let prefix, let local {
            sceneSpelling = local.row(prefix + input)
        } else { sceneSpelling = [] }
        let hasSpelling = !spelling.isEmpty || !sceneSpelling.isEmpty
        if history.count > 0 {
            let last = history.count - 1
            let id = global.key(history.feature(last))
            if let cachedContext, cachedContext.id == id, cachedContext.scenario == scenario,
               cachedContext.prediction == (input == nil) {
                if !hasSpelling, let complete = cachedContext.withoutSpelling { return complete }
                signals = cachedContext.base
            } else {
                for i in 0...last {
                    let row = i == last ? global.row(id: id) : global.row(history.feature(i))
                    mix(row, now: global.step, scale: [0.45, 1.3, 1.9, 2.3][i],
                        specific: i > 0, canReject: input == nil && i == last)
                }
                let sceneRow = prefix.flatMap { local?.row($0 + "*" + context.suffix(2)) } ?? []
                cachedContext = ContextEvidence(id: id, scenario: scenario, prediction: input == nil,
                                                base: signals, sceneRow: sceneRow)
            }
        }
        // Preserve the original summation order even on cache hits. The
        // scene context is always applied after both spelling rows.
        if !spelling.isEmpty {
            let established = spelling.first.map { $0.weight(at: global.step) >= 2.75 } ?? false
            mix(spelling, now: global.step, scale: established ? 1.4 : 0.28,
                specific: established, canReject: true)
        }
        if let local, prefix != nil {
            mix(sceneSpelling, now: local.step, scale: 3.6, specific: true, canReject: true)
            if history.count > 0, let sceneRow = cachedContext?.sceneRow, !sceneRow.isEmpty {
                mix(sceneRow, now: local.step, scale: history.count >= 2 ? 2.4 : 0.2,
                    specific: history.count >= 2, canReject: input == nil && history.count >= 2)
                if !hasSpelling { cachedContext?.withoutSpelling = signals }
            }
        }
        return signals
    }

    // A single reversal cannot veto any word. Avoid hashing every candidate
    // against it until a second matching reversal actually occurs.
    private var canVetoByStrike: Bool {
        guard let lastDoubleStrike, !strikes.isEmpty else { return false }
        return global.step - lastDoubleStrike < 64
    }

    private func veto(_ text: String, key: String?, signal: Signal?) -> Bool {
        if signal?.rejected == true && signal?.strong != true { return true }
        guard let key, let entry = strikes[global.key(key + "/" + text)] else { return false }
        return entry.count >= 2 && global.step - entry.step < 64
    }

    /// A model vote is allowed to introduce a word beyond the decoder's
    /// shortlist. It must still obey explicit corrections of that very word.
    func vetoesForecast(_ text: String, input: String, after context: String, scenario: InputScenario) -> Bool {
        guard canVetoByStrike else { return false }
        return veto(text, key: feedbackKey(input: input, after: context, scenario: scenario), signal: nil)
    }

    /// At most one verified, full-consumption alternative can jump ahead.
    /// Never move supplementary completions, partial paths, or emoji into first.
    /// Return whether a subsequent model must respect the personal decision.
    @discardableResult
    func rank(_ row: inout [Candidate], input: String, after context: String,
              scenario: InputScenario, learned: Bool, eligible: (String) -> Bool = { _ in true }) -> Bool {
        let n = input.utf8.count
        guard row.count > 1, let head = row.first, head.consumed == n,
              !head.isSupplementary, Self.valid(head.text), global.step > 0 || !strikes.isEmpty else { return false }
        let scores = evidence(context, scenario: scenario, input: input)
        let key = canVetoByStrike ? feedbackKey(input: input, after: context, scenario: scenario) : nil
        guard !scores.isEmpty || key != nil else { return false }
        let first = scores[head.text]
        let blocked = veto(head.text, key: key, signal: first)
        let lead = first?.score ?? 0
        let headLength = head.text.utf8.count
        var winner: Int?, best = -Double.infinity
        for i in 1..<min(row.count, 24) {
            let c = row[i]
            guard c.consumed == n, !c.isSupplementary, c.text.utf8.count == headLength else { continue }
            let signal = scores[c.text] ?? Signal()
            let gain = signal.score - lead - 0.04 * Double(i)
            guard gain > best, blocked || (signal.strong && gain > (learned ? 0.9 : 0.7)),
                  Self.valid(c.text), !veto(c.text, key: key, signal: signal), eligible(c.text) else { continue }
            winner = i
            best = gain
        }
        if let winner { row.insert(row.remove(at: winner), at: 0) }
        return winner != nil || first?.strong == true || blocked || scores.values.contains(where: \.rejected)
    }

    /// Return the prefix that must survive a downstream language model.
    @discardableResult
    func predict(_ words: inout [String], after context: String, scenario: InputScenario) -> Int {
        guard !context.isEmpty, global.step > 0 || !strikes.isEmpty else { return 0 }
        let scores = evidence(context, scenario: scenario, input: nil)
        let key = canVetoByStrike ? feedbackKey(input: nil, after: context, scenario: scenario) : nil
        guard !scores.isEmpty || key != nil else { return 0 }
        let head = words.first ?? ""
        let first = scores[head]
        let blocked = veto(head, key: key, signal: first)
        let lead = first?.score ?? 0
        var best: (word: String, score: Double, position: Int)?
        for (word, signal) in scores where word != head && !context.hasSuffix(word) {
            let position: Int
            if signal.strong && signal.score > lead + 0.85 {
                position = 0
            } else if word.utf8.count >= 6 && signal.score >= 0.70 {
                position = signal.score >= 1.5 ? 2 : 5
            } else { continue }
            guard position == 0 || !words.isEmpty else { continue }
            if let current = words.firstIndex(of: word), current <= position { continue }
            if let best, (best.position, -best.score, best.word) <= (position, -signal.score, word) { continue }
            guard !veto(word, key: key, signal: signal) else { continue }
            best = (word, signal.score, position)
        }
        if let best {
            words.removeAll { $0 == best.word }
            words.insert(best.word, at: min(words.count, best.position))
        }
        if blocked, words.first == head,
           let i = words.indices.dropFirst().first(where: { !veto(words[$0], key: key, signal: scores[words[$0]]) }) {
            words.insert(words.remove(at: i), at: 0)
        }
        if let best { return best.position + 1 }
        // Even with an unchanged row, never override a confirmed preference
        // or promote a rejected alternative back into the first slot.
        return blocked || first?.strong == true || key != nil || scores.values.contains(where: \.rejected) ? 1 : 0
    }
}
