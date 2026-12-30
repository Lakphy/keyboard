import Foundation

@MainActor protocol LocalContinuationPredictor: AnyObject {
    var isAvailable: Bool { get }
    var isReady: Bool { get }
    func prewarm()
    func stop()
    func predict(after context: String, candidates: [String], timeout: Duration) async -> [String]
}

/// Optional only. The owner checks the user's switch, revision, focus and
/// confirmed caret before calling, and rechecks them after suspension.
@MainActor final class LocalQwen: LocalContinuationPredictor {
    static let shared = LocalQwen()
    private let directory: URL
    private var worker: LocalQwenProcess?
    private var idle: Task<Void, Never>?
    private var retryAfter: ContinuousClock.Instant?
    private(set) var isReady = false

    init(directory: URL? = nil) {
        self.directory = directory ?? Self.defaultDirectory
    }

    static var defaultDirectory: URL {
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["KEYBOARD_QWEN_DIR"], path.hasPrefix("/") {
            return URL(filePath: path, directoryHint: .isDirectory)
        }
        #endif
        return URL.applicationSupportDirectory.appending(path: "keyboard/LocalQwen", directoryHint: .isDirectory)
    }

    /// A cheap presence check only. Verification and startup are off the input thread.
    var isAvailable: Bool { LocalQwenProcess.present(in: directory) }

    func prewarm() {
        guard worker == nil, retryAfter.map({ $0 <= .now }) ?? true, isAvailable else { return }
        let active = LocalQwenProcess(directory)
        worker = active
        Task { [weak self] in
            let ok = await active.start()
            guard let self, self.worker === active else { active.stop(); return }
            if ok {
                self.isReady = true
                self.scheduleIdle()
            } else {
                self.failed()
            }
        }
    }

    private func scheduleIdle() {
        idle?.cancel()
        idle = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(120)) } catch { return }
            self?.stop()
        }
    }

    func stop() {
        idle?.cancel()
        idle = nil
        worker?.stop()
        worker = nil
        isReady = false
        retryAfter = nil
    }

    private func failed() {
        stop()
        retryAfter = .now + .seconds(60)
    }

    /// At most one in-flight request. Never queue old commits or send a prompt
    /// while cold-starting the worker. The fast engine remains usable throughout.
    func predict(after context: String, candidates: [String], timeout: Duration = .milliseconds(220)) async -> [String] {
        guard !Task.isCancelled, timeout > .zero,
              let request = LocalQwenRow(context: context, candidates: candidates) else { return [] }
        guard isReady, let active = worker else { prewarm(); return [] }
        scheduleIdle()
        let deadline = ContinuousClock.now + min(timeout, .seconds(1))
        let reply = await active.score(request.line, until: deadline)
        guard worker === active else { return [] }
        guard let reply else { failed(); return [] }
        guard !Task.isCancelled, ContinuousClock.now < deadline else { return [] }
        return request.merge(reply)
    }
}

/// The worker sees committed Hanzi and engine suggestions (which may reflect
/// learned preferences), never raw keys, the document or the learning files.
struct LocalQwenRow: Sendable {
    private let context: String
    private let candidates: [String]
    private let scored: [String]

    static let sensitive = ["密码", "口令", "密钥", "私钥", "验证码", "助记词", "安全码", "身份证", "银行卡", "信用卡号", "手机号"]
    private static let blocked = Set("艹肏屌妓嫖淫奸婊逼屎尿滚操杀死贱傻蠢癌".utf16)
    private static func han(_ text: String, _ lengths: ClosedRange<Int>) -> Bool {
        lengths.contains(text.utf16.count) && text.utf16.allSatisfy { (0x4e00..<0xa000).contains($0) }
    }

    init?(context: String, candidates: [String]) {
        guard Self.han(context, 4...48), !Self.sensitive.contains(where: context.contains),
              candidates.count <= 9, Set(candidates).count == candidates.count,
              candidates.allSatisfy({ Self.han($0, 1...6) }) else { return nil }
        self.context = context
        self.candidates = candidates
        scored = candidates.filter { Self.han($0, 2...4) && !Self.sensitive.contains(where: $0.contains) }
    }

    var line: String { ([context] + scored).joined(separator: "\t") + "\n" }

    /// Keep the first two slots and single-character fallback candidates intact.
    /// Whole-word log probabilities have a length bias, so mix them with the
    /// baseline rank and a bounded length correction. Only two novel words can enter.
    func merge(_ response: String) -> [String] {
        let fields = response.split(separator: "\t", omittingEmptySubsequences: false)
        let divider = scored.count + 1
        guard fields.count >= divider + 1, fields[0] == "v1", fields[divider] == "#",
              (fields.count - divider - 1).isMultiple(of: 2), fields.count <= divider + 25 else { return [] }
        func score(_ value: Substring) -> Double? {
            guard let number = Double(value), (-500...0.001).contains(number) else { return nil }
            return number
        }
        var ranks = [String: Double]()
        for (index, word) in scored.enumerated() {
            guard let logP = score(fields[index + 1]), let old = candidates.firstIndex(of: word) else { return [] }
            ranks[word] = logP / sqrt(Double(word.utf16.count)) - 0.35 * Double(old)
        }
        var added = [String]()
        for index in stride(from: divider + 1, to: fields.count, by: 2) {
            let word = String(fields[index])
            guard Self.han(word, 2...4), let logP = score(fields[index + 1]) else { return [] }
            guard added.count < 2, logP >= -5, !candidates.contains(word), !added.contains(word),
                  !context.hasSuffix(word), !word.utf16.contains(where: Self.blocked.contains),
                  !Self.sensitive.contains(where: (context + word).contains) else { continue }
            added.append(word)
            ranks[word] = logP / sqrt(Double(word.utf16.count)) - 1.75
        }
        let protectedCount = min(candidates.count, 2)
        let slots = candidates.indices.dropFirst(protectedCount).filter { ranks[candidates[$0]] != nil }
        let pool = slots.map { candidates[$0] } + added
        var result = candidates
        let sorted = pool.sorted {
            let a = ranks[$0]!, b = ranks[$1]!
            return a != b ? a > b : $0 < $1
        }
        for (slot, word) in zip(slots, sorted) { result[slot] = word }
        result.append(contentsOf: sorted.dropFirst(slots.count).prefix(9 - result.count))
        return result
    }
}
