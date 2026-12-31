import Foundation
import OSLog
import Synchronization

/// A bounded index of eviction priorities. Changes and immediate undo only
/// repair one heap path, even when a new spelling or suffix fills the store.
/// Kept out of Codable snapshots and rebuilt once when a file is opened.
struct MemoryEvictions: Sendable {
    private struct Item: Sendable {
        let key: String
        let priority: UInt64
        func precedes(_ other: Item) -> Bool {
            (priority, key) < (other.priority, other.key)
        }
    }

    private var heap = [Item]()
    private var positions = [String: Int]()
    var oldest: String? { heap.first?.key }

    mutating func update(_ key: String, priority: UInt64?) {
        var i = positions[key] ?? heap.count
        if let priority {
            let item = Item(key: key, priority: priority)
            if i == heap.count { heap.append(item) } else { heap[i] = item }
            positions[key] = i
        } else {
            guard i < heap.count else { return }
            positions[key] = nil
            let last = heap.removeLast()
            guard i < heap.count else { return }
            heap[i] = last
            positions[last.key] = i
        }
        while i > 0 {
            let parent = (i - 1) / 2
            guard heap[i].precedes(heap[parent]) else { break }
            swap(i, parent)
            i = parent
        }
        while i * 2 + 1 < heap.count {
            var child = i * 2 + 1
            if child + 1 < heap.count, heap[child + 1].precedes(heap[child]) { child += 1 }
            guard heap[child].precedes(heap[i]) else { break }
            swap(i, child)
            i = child
        }
    }

    private mutating func swap(_ a: Int, _ b: Int) {
        heap.swapAt(a, b)
        positions[heap[a].key] = a
        positions[heap[b].key] = b
    }
}

/// Personal spelling choices. Only explicit confirmations advance the clock.
/// The engine gates use, so a disabled store need not open its file at all.
public final class LearningStore: Sendable {
    static let capacity = 8_192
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
            // Preserve the fast initial decay and let repeatedly confirmed
            // spellings survive a long absence at low confidence. One-off
            // choices still expire after 2,048 unrelated confirmations.
            let age = Double(now - order)
            guard (weight ?? 1) >= 1.8, age > 1024 else { return exp2(-age / 512) }
            return exp2(-2 - (age - 1024) / 8192)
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

        func contains(_ word: String) -> Bool {
            text == word || alternatives?.contains { $0.text == word } == true
        }

        init?(removing word: String, from old: Entry) {
            var rest = (old.alternatives ?? []).filter { $0.text != word }
            if old.text == word {
                guard !rest.isEmpty else { return nil }
                let next = rest.removeFirst()
                text = next.text
                // The on-disk leader must have at least one vote. Rivals
                // may have decayed below that minimum before promotion.
                weight = max(1, next.weight)
            } else {
                text = old.text
                weight = old.weight
            }
            order = old.order
            alternatives = rest.isEmpty ? nil : rest
            lastAlternative = nil
            transition = nil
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
        var evictions = MemoryEvictions()

        mutating func set(_ key: String, to entry: Entry?) {
            entries[key] = entry
            evictions.update(key, priority: entry?.order)
        }

        mutating func loadIfNeeded(_ url: URL) {
            guard !loaded, active else { return }
            loaded = true
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  let bytes = attrs[.size] as? Int, bytes <= 24_000_000,
                  let data = try? Data(contentsOf: url),
                  let saved = try? JSONDecoder().decode([String: Entry].self, from: data),
                  saved.count <= capacity else { return }
            for (key, entry) in saved where entry.valid(for: key) { set(key, to: entry) }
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

    /// A single confirmation may just be Space on the default spelling.
    /// Return this evidence from the same lookup as the sorted alternatives.
    /// Old records with unknown counts and contested choices stay protected.
    func ranking(for code: String) -> (words: [String], single: Bool)? {
        state.withLock {
            guard $0.active else { return nil }
            $0.loadIfNeeded(url)
            guard let entry = $0.entries[code] else { return nil }
            return (entry.ranked(at: $0.order), entry.weight == 1 && entry.alternatives == nil)
        }
    }

    func ranked(for code: String) -> [String] { ranking(for: code)?.words ?? [] }

    func preferred(for code: String) -> String? { ranked(for: code).first }

    func forget(_ text: String) {
        writer.sync {
            // Serialize an explicit deletion with setActive. While paused,
            // never attach the disk snapshot to the live input engine.
            let active = state.withLock { $0.active }
            let target = active ? self : LearningStore(url: url)
            let changed = target.state.withLock { state in
                state.loadIfNeeded(url)
                state.lastChange = nil
                var changed = false
                for (code, entry) in state.entries where entry.contains(text) {
                    state.set(code, to: Entry(removing: text, from: entry))
                    changed = true
                }
                if changed { state.dirty = true }
                return changed
            }
            guard changed else { return }
            if active { writer.async { self.saveIfNeeded() } }
            else { target.flush() }
        }
    }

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
            var evicted: Eviction?
            if previous == nil, state.entries.count >= Self.capacity,
               let key = state.evictions.oldest, let old = state.entries[key] {
                evicted = (key, old)
                state.set(key, to: nil)
            }
            state.set(input, to: Entry(confirming: text, at: state.order, previous: previous))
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
                state.set(input, to: previous)
                if let evicted { state.set(evicted.key, to: evicted.value) }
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
