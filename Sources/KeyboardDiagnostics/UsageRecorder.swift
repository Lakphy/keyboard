import Foundation
import OSLog

/// Main-actor work is limited to updating a bounded set of counters and
/// scheduling one flush per burst. All storage and decoding run on the same
/// FIFO, so a completed clear also covers every previously submitted write.
@MainActor public final class UsageRecorder {
    nonisolated private static let logger = Logger(subsystem: "org.lakphy.inputmethod.keyboard", category: "diagnostics")
    private let queue = DispatchQueue(label: "keyboard.diagnostics", qos: .utility)
    private let journal: UsageJournal
    private var window = DayWindow(now: Date())
    private var batch: Batch
    private var pending = ChoiceFile()
    private var dirty = false
    private var scheduled: Task<Void, Never>?
    private var midnight: Task<Void, Never>?
    private var configured = false
    public private(set) var enabled = false
    public private(set) var captureChoices = false
    public private(set) var generation: UInt64 = 0
    public var onFailure: ((String) -> Void)?

    public init(directory: URL, build: Int = 0, model: Int = 26) {
        journal = UsageJournal(directory: directory)
        batch = Batch(day: window.today, build: max(0, min(build, 999999999)), model: max(0, min(model, 9999)))
    }

    deinit {
        midnight?.cancel()
        scheduled?.cancel()
    }

    public func configure(enabled: Bool, captureChoices: Bool) {
        let capture = enabled && captureChoices
        guard !configured || enabled != self.enabled || capture != self.captureChoices else { return }
        let startup = !configured
        configured = true
        self.enabled = enabled
        self.captureChoices = capture
        generation &+= 1
        if !capture { pending = ChoiceFile() }
        if !enabled { discard() }
        if !capture { enqueue { try $0.clear(onlyChoices: true) } }
        if startup {
            enqueue { journal in
                try journal.storage.withExclusiveAccess { try journal.storage.discardInterruptedWrites() }
            }
            maintain()
        }
    }

    private func maintain() {
        enqueue { try $0.update() }
        if captureChoices { enqueue { try $0.updateChoices() } }
        midnight?.cancel()
        let delay = max(1, window.nextDay.timeIntervalSinceNow + 1)
        midnight = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.submit()
            self.rollover()
            self.maintain()
        }
    }

    private func rollover() {
        window = DayWindow(now: Date())
        batch = Batch(day: window.today, build: batch.build, model: batch.model)
    }

    private func prepare() {
        if Date() >= window.nextDay {
            submit()
            rollover()
        }
        if !dirty {
            scheduled = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                self?.submit()
            }
        }
        dirty = true
    }

    public func record(_ event: UsageEvent) {
        guard enabled else { return }
        prepare()
        batch.totals.record(event)
    }

    public func measure(_ timing: Timing, nanos: UInt64) {
        guard enabled else { return }
        prepare()
        batch.totals.measure(timing, nanos: nanos)
    }

    public func select(_ kind: InputKind, context: Bool, rank: Int, method: UsageEvent) {
        guard enabled else { return }
        prepare()
        batch.totals.select(kind, context: context, rank: rank, method: method)
    }

    public func sample(first: String, chosen: String, rank: Int, kind: InputKind, context: Bool) {
        guard captureChoices else { return }
        prepare()
        if let sample = ChoiceSample(first: first, chosen: chosen, rank: rank, kind: kind, context: context, day: batch.day) {
            pending.add(sample)
        }
    }

    /// Invalidate in-flight sample reads, then remove the word from both
    /// the current batch and any earlier batches already on the writer FIFO.
    public func forget(_ text: String) {
        guard ChoiceSample.shortWord(text) else { return }
        generation &+= 1
        pending.forget(text)
        enqueue { try $0.updateChoices(forgetting: text) }
    }

    private func enqueue(_ work: @escaping @Sendable (UsageJournal) throws -> Void) {
        let epoch = generation
        queue.async { [journal, weak self] in
            do { try work(journal) }
            catch {
                Self.logger.error("Local diagnostics operation failed")
                let message = (error as? LocalizedError)?.errorDescription ?? DiagnosticsError.write.localizedDescription
                Task { @MainActor [weak self] in
                    guard let self, self.generation == epoch else { return }
                    self.onFailure?(message)
                }
            }
        }
    }

    private func discard() {
        scheduled?.cancel()
        scheduled = nil
        dirty = false
        batch.totals = Counters()
        pending = ChoiceFile()
    }

    private func submit() {
        guard dirty else { return }
        let snapshot = batch
        let pairs = pending.pairs
        discard()
        let totals = snapshot.totals
        if !totals.events.isEmpty || !totals.ranks.isEmpty || !totals.microseconds.isEmpty {
            enqueue { try $0.update(snapshot) }
        }
        if !pairs.isEmpty { enqueue { try $0.updateChoices(pairs) } }
    }

    /// Used only on process exit. Settings use async barriers instead.
    public func flush() {
        submit()
        queue.sync {}
    }

    private func run<T: Sendable>(_ work: @escaping @Sendable (UsageJournal) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [journal] in continuation.resume(with: Result { try work(journal) }) }
        }
    }

    public func report() async throws -> UsageReport {
        submit()
        return try await run { try $0.update() }
    }

    public func choices() async throws -> [ChoiceSample] {
        guard captureChoices else { return [] }
        let epoch = generation
        submit()
        let result = try await run { try $0.updateChoices() }
        return captureChoices && epoch == generation ? result : []
    }

    public func clear(onlyChoices: Bool = false) async throws {
        generation &+= 1
        if onlyChoices { pending = ChoiceFile() }
        else { discard() }
        try await run { try $0.clear(onlyChoices: onlyChoices) }
    }
}
