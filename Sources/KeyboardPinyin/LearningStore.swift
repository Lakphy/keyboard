import Foundation
import OSLog

/// Only explicit selections are eligible for local learning. Keep one preferred
/// conversion per spelling, bounded to the most recent 2,048 distinct codes.
public final class LearningStore {
    private struct Entry: Codable, Sendable {
        let text: String
        let order: UInt64
    }
    private var entries: [String: Entry]
    private var order: UInt64
    private let url: URL
    private let writer = DispatchQueue(label: "org.lakphy.keyboard.learn", qos: .utility)
    private var pending: DispatchWorkItem?
    public init(url: URL) {
        self.url = url
        let data = try? Data(contentsOf: url)
        let saved = data.flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        entries = saved
        order = saved.values.map(\.order).max() ?? 0
    }

    func preferred(for code: String) -> String? { entries[code]?.text }

    func record(input: String, text: String) {
        guard !input.isEmpty, !text.isEmpty, text != input, input.utf8.count <= 127, text.utf8.count <= 256 else { return }
        order &+= 1
        entries[input] = Entry(text: text, order: order)
        if entries.count > 2048, let oldest = entries.min(by: { $0.value.order < $1.value.order }) {
            entries.removeValue(forKey: oldest.key)
        }
        pending?.cancel()
        let task = DispatchWorkItem { [entries, url] in
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try JSONEncoder().encode(entries).write(to: url, options: .atomic)
            } catch {
                Logger(subsystem: "org.lakphy.inputmethod.keyboard", category: "learning").error("keyboard未能保存用户选词")
            }
        }
        pending = task
        writer.asyncAfter(deadline: .now() + .milliseconds(300), execute: task)
    }

    public func flush() {
        guard let pending else { return }
        writer.sync {
            pending.perform()
            pending.cancel()
        }
        self.pending = nil
    }

    public func clear() {
        entries.removeAll()
        pending?.cancel()
        pending = nil
        writer.sync {
            if FileManager.default.fileExists(atPath: url.path) {
                do { try FileManager.default.removeItem(at: url) }
                catch { Logger(subsystem: "org.lakphy.inputmethod.keyboard", category: "learning").error("keyboard未能删除用户选词文件") }
            }
        }
    }
}
