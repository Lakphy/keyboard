import Foundation

/// One decode has two independent uses. A late spelling hint may be read by a
/// later keystroke but can never rewrite a row that was already published.
struct LocalForecast {
    var words: [String] = []
    var scores: [String: Double] = [:]
}

@MainActor protocol LocalContinuationPredictor: AnyObject {
    var isAvailable: Bool { get }
    var isReady: Bool { get }
    func prewarm()
    func stop()
    func forecast(after context: String, candidates: [String], protectedPrefix: Int, timeout: Duration) async -> LocalForecast
}

/// Optional only. The owner checks the user's switch, revision, focus and
/// confirmed caret before calling, and rechecks them after suspension.
@MainActor final class LocalQwen: LocalContinuationPredictor {
    static let shared = LocalQwen()
    private let resources: LocalQwenResources
    private var worker: LocalQwenProcess?
    private var idle: Task<Void, Never>?
    private var retryAfter: ContinuousClock.Instant?
    enum State { case idle, warming, ready, unavailable }
    var stateChanged: ((State) -> Void)?
    private(set) var state = State.idle {
        didSet { if oldValue != state { stateChanged?(state) } }
    }
    var isReady: Bool { state == .ready }

    init(bundle: Bundle = .main) {
        resources = LocalQwenResources(bundle: bundle)
    }

    init(directory: URL) {
        resources = LocalQwenResources(directory: directory)
    }

    /// Runtime checks presence once at startup and on opening preferences.
    /// File reads, validation and launch always run on the worker queue.
    var isAvailable: Bool { resources.isAvailable }

    func prewarm() {
        guard worker == nil, retryAfter.map({ $0 <= .now }) ?? true else { return }
        let active = LocalQwenProcess(resources)
        state = .warming
        worker = active
        Task { [weak self] in
            let ok = await active.start()
            guard let self, self.worker === active else { active.stop(); return }
            if ok {
                self.state = .ready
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
        state = .idle
        retryAfter = nil
    }

    private func failed() {
        stop()
        retryAfter = .now + .seconds(60)
        state = .unavailable
    }

    func predict(after context: String, candidates: [String], protectedPrefix: Int = 2,
                 timeout: Duration = .milliseconds(220)) async -> [String] {
        await forecast(after: context, candidates: candidates, protectedPrefix: protectedPrefix, timeout: timeout).words
    }

    func spellingScores(after context: String, candidates: [String], timeout: Duration) async -> [String: Double] {
        await forecast(after: context, candidates: candidates, protectedPrefix: 2, timeout: timeout).scores
    }

    /// An empty list asks only for likely next words, never raw Pinyin.
    /// Do not queue old commits or hold a key waiting for a cold worker.
    func forecast(after context: String, candidates: [String], protectedPrefix: Int,
                  timeout: Duration) async -> LocalForecast {
        guard !Task.isCancelled, timeout > .zero,
              let request = LocalQwenRow(context: context, candidates: candidates,
                                         minimumContext: candidates.isEmpty ? 2 : 4) else { return .init() }
        guard isReady, let active = worker else { prewarm(); return .init() }
        scheduleIdle()
        let deadline = ContinuousClock.now + min(timeout, .seconds(1))
        let reply = await active.score(request.line, until: deadline)
        guard worker === active else { return .init() }
        guard let reply else { failed(); return .init() }
        guard !Task.isCancelled, ContinuousClock.now < deadline else { return .init() }
        return request.forecast(reply, protectedPrefix: protectedPrefix)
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

    init?(context: String, candidates: [String], minimumContext: Int = 4) {
        guard (2...48).contains(minimumContext), Self.han(context, minimumContext...48),
              !Self.sensitive.contains(where: context.contains),
              candidates.count <= 9, Set(candidates).count == candidates.count,
              candidates.allSatisfy({ Self.han($0, 1...6) }) else { return nil }
        self.context = context
        self.candidates = candidates
        scored = candidates.filter { Self.han($0, 2...4) && !Self.sensitive.contains(where: $0.contains) }
    }

    var line: String { ([context] + scored).joined(separator: "\t") + "\n" }

    private struct Scores {
        var supplied = [String: Double]()
        var discoveries = [(word: String, logP: Double)]()
        var spelling: [String: Double] {
            Dictionary(uniqueKeysWithValues: discoveries.map { ($0.word, $0.logP) })
        }
    }

    private func eligible(_ word: String) -> Bool {
        !context.hasSuffix(word) && !word.utf16.contains(where: Self.blocked.contains)
            && !Self.sensitive.contains(where: (context + word).contains)
    }

    /// Validate the entire message before using even the first score. Both
    /// callers see the same bounded discoveries from the single model reply.
    private func parse(_ response: String) -> Scores? {
        let fields = response.split(separator: "\t", omittingEmptySubsequences: false)
        let divider = scored.count + 1
        guard fields.count >= divider + 1, fields[0] == "v1", fields[divider] == "#",
              (fields.count - divider - 1).isMultiple(of: 2), fields.count <= divider + 25 else { return nil }
        func score(_ value: Substring) -> Double? {
            guard let number = Double(value), (-500...0.001).contains(number) else { return nil }
            return number
        }
        var result = Scores()
        for (index, word) in scored.enumerated() {
            guard let logP = score(fields[index + 1]) else { return nil }
            result.supplied[word] = logP
        }
        for index in stride(from: divider + 1, to: fields.count, by: 2) {
            let word = String(fields[index])
            guard Self.han(word, 2...4), let logP = score(fields[index + 1]) else { return nil }
            if eligible(word), !result.discoveries.contains(where: { $0.word == word }) {
                result.discoveries.append((word, logP))
            }
        }
        return result
    }

    func spellingScores(_ response: String) -> [String: Double] {
        parse(response)?.spelling ?? [:]
    }

    func forecast(_ response: String, protectedPrefix: Int) -> LocalForecast {
        guard let scores = parse(response) else { return .init() }
        return LocalForecast(words: candidates.isEmpty ? [] : merge(scores, protectedPrefix: protectedPrefix),
                             scores: scores.spelling)
    }

    /// Keep the v19 tail ordering and only consider moving a word already
    /// admitted to that row. The default preserves historical replay tools.
    func merge(_ response: String, protectedPrefix: Int = 2) -> [String] {
        guard let scores = parse(response) else { return [] }
        return merge(scores, protectedPrefix: protectedPrefix)
    }

    private func merge(_ scores: Scores, protectedPrefix: Int) -> [String] {
        var ranks = [String: Double]()
        for (old, word) in candidates.enumerated() {
            guard let logP = scores.supplied[word] else { continue }
            ranks[word] = logP / sqrt(Double(word.utf16.count)) - 0.35 * Double(old)
        }
        var added = [String]()
        for (word, logP) in scores.discoveries where logP >= -5 && !candidates.contains(word) {
            added.append(word)
            ranks[word] = logP / sqrt(Double(word.utf16.count)) - 1.75
            if added.count == 2 { break }
        }
        let slots = candidates.indices.dropFirst(max(2, protectedPrefix)).filter { ranks[candidates[$0]] != nil }
        let pool = slots.map { candidates[$0] } + added
        var result = candidates
        let sorted = pool.sorted {
            let a = ranks[$0]!, b = ranks[$1]!
            return a != b ? a > b : $0 < $1
        }
        for (slot, word) in zip(slots, sorted) { result[slot] = word }
        result.append(contentsOf: sorted.dropFirst(slots.count).prefix(9 - result.count))

        // A learned lead, dictionary completion, or single-character lead
        // cannot move. An unprotected head needs both a high absolute model
        // probability and a large lead after the original rank prior.
        guard protectedPrefix == 0, let head = result.first, let first = ranks[head] else { return result }
        var best = first + 0.8, winner: Int?
        for index in result.indices.dropFirst() {
            let word = result[index]
            guard let logP = scores.supplied[word] ?? scores.discoveries.first(where: { $0.word == word })?.logP,
                  logP >= -2.5, ranks[word] != nil, eligible(word) else { continue }
            let rank = candidates.firstIndex(of: word) ?? 5
            let score = logP / sqrt(Double(word.utf16.count)) - 0.15 * Double(rank)
            if score > best { best = score; winner = index }
        }
        guard let winner else { return result }
        // Keep the previous lead in the next word slot, preserving all
        // single-character and otherwise unscored candidates in place.
        var promoted = result[winner]
        for index in 0...winner where ranks[result[index]] != nil {
            swap(&promoted, &result[index])
        }
        return result
    }
}
