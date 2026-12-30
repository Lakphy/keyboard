import Foundation
import OSLog
import Synchronization

/// Personal spelling choices. Only explicit confirmations advance the clock.
/// The engine gates use, so a disabled store need not open its file at all.
public final class LearningStore: Sendable {
    private static let capacity = 2_048
    private static let choicesPerCode = 4
    private static let minimumWeight = 1.0 / 16
    private static let maximumWeight = 4.0

    private struct Choice: Codable, Sendable {
        let text: String
        let weight: Double
    }

    // Maintain the old {code: {text, order}} shape. Previous versions can
    // still read the winning text. New fields are optional on older records.
    private struct Entry: Codable, Sendable {
        let text: String
        let order: UInt64
        let weight: Double?
        let alternatives: [Choice]?
        // If the latest confirmation lost to an established preference,
        // remember its position without storing another copy of the text.
        let lastAlternative: Int?
        // A promoted word owes its lead to the two-confirmation shortcut.
        // The displaced leader is then the first alternative. Only an
        // immediate return to that word counts as a reversal.
        private enum Transition: Int { case promoted = 1, restored = 2 }
        // Ignore unknown transition codes without losing the other spellings.
        private let transition: Int?

        private func decay(at now: UInt64) -> Double {
            exp2(-Double(now - order) / 512)
        }

        // Choices age at the same rate between updates. Sort only on
        // confirmation, never while the user is typing a prefix.
        func ranked(at now: UInt64) -> [String] {
            let factor = decay(at: now)
            guard (weight ?? 1) * factor >= minimumWeight else { return [] }
            var words = [text]
            if let alternatives {
                for choice in alternatives where choice.weight * factor >= minimumWeight {
                    words.append(choice.text)
                }
            }
            return words
        }

        init(confirming word: String, at now: UInt64, previous: Entry?) {
            var strength = 1.0
            var choices = [Choice]()
            var change: Transition?
            if let previous {
                let factor = previous.decay(at: now)
                let weight = previous.weight ?? 1
                let prior = weight * factor >= 1 ? previous.transition.flatMap(Transition.init(rawValue:)) : nil
                let restored = prior == .restored
                func update(_ text: String, _ weight: Double, retention: Double = 0.75) {
                    let retained = weight * factor
                    if text == word {
                        strength += retained
                    } else if retained * retention >= minimumWeight, choices.count < choicesPerCode - 1 {
                        // Competition on this spelling is stronger evidence
                        // of a changed habit than typing unrelated words.
                        choices.append(Choice(text: text, weight: retained * retention))
                    }
                }
                update(previous.text, weight, retention: restored ? 0.85 : 0.75)
                for choice in previous.alternatives ?? [] { update(choice.text, choice.weight) }
                // After a reversal rely on ordinary evidence. Even the
                // strongest restored preference loses to three confirmations
                // (4 * 0.85³ < 3). No extra work on the query path.
                if restored {
                    if strength < (choices.first?.weight ?? 0) || word == previous.text {
                        change = .restored
                    }
                } else if prior == .promoted, previous.alternatives?.first?.text == word {
                    change = .restored
                } else if let rank = previous.lastAlternative, let row = previous.alternatives,
                          row.indices.contains(rank), row[rank].text == word,
                          let incumbent = choices.first, strength < incumbent.weight {
                    strength = incumbent.weight
                    change = .promoted
                }
            }
            let selected = Choice(text: word, weight: min(maximumWeight, strength))
            let position = choices.firstIndex { $0.weight <= selected.weight } ?? choices.endIndex
            choices.insert(selected, at: position)
            lastAlternative = position == 0 ? nil : position - 1
            text = choices[0].text
            transition = change?.rawValue
            order = now
            weight = choices[0].weight
            alternatives = choices.count == 1 ? nil : Array(choices.dropFirst())
        }

        func valid(for code: String) -> Bool {
            guard (1...UInt64.max / 2).contains(order), (1...maximumWeight).contains(weight ?? 1),
                  LearningStore.valid(code, text), (alternatives?.count ?? 0) < choicesPerCode else { return false }
            var previous = weight ?? 1
            var seen: Set<String> = [text]
            for choice in alternatives ?? [] {
                guard LearningStore.valid(code, choice.text), seen.insert(choice.text).inserted,
                      (minimumWeight...previous).contains(choice.weight) else { return false }
                previous = choice.weight
            }
            return true
        }
    }

    private static func valid(_ code: String, _ text: String) -> Bool {
        !code.isEmpty && code.utf8.count <= 127 && code.utf8.allSatisfy { (97...122).contains($0) || $0 == 39 }
            && !text.isEmpty && text != code && text.utf8.count <= 256
            && !text.utf8.contains(where: { $0 < 32 || $0 == 127 })
    }

    private struct State: Sendable {
        var active = true
        var loaded = false
        var dirty = false
        var order: UInt64 = 0
        var lastChange: UUID?
        var entries: [String: Entry] = [:]

        mutating func loadIfNeeded(_ url: URL) {
            guard !loaded, active else { return }
            loaded = true
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  let bytes = attrs[.size] as? Int, bytes <= 6_000_000,
                  let data = try? Data(contentsOf: url),
                  let saved = try? JSONDecoder().decode([String: Entry].self, from: data),
                  saved.count <= capacity else { return }
            entries = saved.filter { $0.value.valid(for: $0.key) }
            order = entries.values.map(\.order).max() ?? 0
        }
    }

    private let state = Mutex(State())
    private let url: URL
    private let writer = DispatchQueue(label: "org.lakphy.keyboard.learn", qos: .utility)

    public init(url: URL) { self.url = url }

    func setActive(_ active: Bool) {
        // Serialize both directions with flush and clear. A fast re-enable
        // must not read an older file during the last confirmed write.
        writer.sync {
            if active {
                state.withLock {
                    $0.active = true
                    $0.loadIfNeeded(url)
                }
            } else {
                state.withLock { $0.active = false }
                saveIfNeeded()
                state.withLock { $0 = State(active: false) }
            }
        }
    }

    func ranked(for code: String) -> [String] {
        state.withLock {
            guard $0.active else { return [] }
            $0.loadIfNeeded(url)
            return $0.entries[code]?.ranked(at: $0.order) ?? []
        }
    }

    func preferred(for code: String) -> String? { ranked(for: code).first }

    @discardableResult
    func record(input: String, text: String) -> (() -> Void)? {
        guard Self.valid(input, text) else { return nil }
        let change = UUID()
        typealias Eviction = (key: String, value: Entry)
        let result = state.withLock { state -> (Entry?, Eviction?, Bool)? in
            guard state.active else { return nil }
            state.loadIfNeeded(url)
            let previous = state.entries[input]
            state.lastChange = change
            state.order += 1
            state.entries[input] = Entry(confirming: text, at: state.order, previous: previous)
            let evicted = state.entries.count > Self.capacity
                ? state.entries.min(by: { $0.value.order < $1.value.order }) : nil
            if let evicted { state.entries.removeValue(forKey: evicted.key) }
            let schedule = !state.dirty
            state.dirty = true
            return (previous, evicted, schedule)
        }
        guard let (previous, evicted, schedule) = result else { return nil }
        // A queued write retains no snapshot. Rapid selections only mutate
        // one bucket, and clearing cannot resurrect a stale copy on disk.
        if schedule {
            writer.asyncAfter(deadline: .now() + .milliseconds(500)) { self.saveIfNeeded() }
        }
        return { [weak self] in
            guard let self else { return }
            let save = state.withLock { state in
                guard state.active, state.lastChange == change else { return false }
                state.lastChange = nil
                state.order -= 1
                state.entries[input] = previous
                if let evicted { state.entries[evicted.key] = evicted.value }
                state.dirty = true
                return true
            }
            if save { writer.async { self.saveIfNeeded() } }
        }
    }

    private func saveIfNeeded() {
        guard let entries = state.withLock({ state -> [String: Entry]? in
            guard state.dirty else { return nil }
            state.dirty = false
            return state.entries
        }) else { return }
        do {
            let files = FileManager.default
            try files.createDirectory(at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(entries).write(to: url, options: .atomic)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            Logger(subsystem: "org.lakphy.inputmethod.keyboard", category: "learning").error("keyboard未能保存用户选词")
        }
    }

    public func flush() { writer.sync { saveIfNeeded() } }

    public func clear() {
        writer.sync {
            state.withLock { $0 = State(active: $0.active, loaded: true) }
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attrs[.type] as? FileAttributeType == .typeRegular else { return }
            do { try FileManager.default.removeItem(at: url) }
            catch { Logger(subsystem: "org.lakphy.inputmethod.keyboard", category: "learning").error("keyboard未能删除用户选词文件") }
        }
    }
}
