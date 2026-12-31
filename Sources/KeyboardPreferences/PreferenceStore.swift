import Foundation
import Observation

@MainActor @Observable
public final class PreferenceStore {
    private struct Options: Codable, Equatable {
        var pageSize = 7
        var automaticSizing = true
        var chinesePunctuation = true
        var correctionEnabled = true
        var showPredictions = true
        var localQwenEnabled = false
        var learningEnabled = false
        var persistTopics = false
        var enhancedLearning = false
        var separateScenarios = false
        var diagnosticsEnabled = false
        var captureChoices = false

        init(enableLocalFeatures: Bool = true) {
            if enableLocalFeatures { self = withAllLocalFeatures }
        }

        var withAllLocalFeatures: Self {
            var enabled = self
            enabled.showPredictions = true
            enabled.localQwenEnabled = true
            enabled.learningEnabled = true
            enabled.persistTopics = true
            enabled.enhancedLearning = true
            enabled.separateScenarios = true
            enabled.diagnosticsEnabled = true
            enabled.captureChoices = true
            return enabled
        }

        init(from decoder: Decoder) throws {
            // Only a fresh install gets the new defaults. A saved file keeps the
            // previous defaults for missing keys, including disabled child options.
            self.init(enableLocalFeatures: false)
            let values = try decoder.container(keyedBy: CodingKeys.self)
            pageSize = min(9, max(5, try values.decode(Int.self, forKey: .pageSize)))
            // Older releases always wrote the default 7, even if the user never changed it.
            automaticSizing = try values.decodeIfPresent(Bool.self, forKey: .automaticSizing) ?? (pageSize == 7)
            chinesePunctuation = try values.decode(Bool.self, forKey: .chinesePunctuation)
            correctionEnabled = try values.decodeIfPresent(Bool.self, forKey: .correctionEnabled) ?? true
            showPredictions = try values.decodeIfPresent(Bool.self, forKey: .showPredictions) ?? true
            localQwenEnabled = try values.decodeIfPresent(Bool.self, forKey: .localQwenEnabled) ?? false
            learningEnabled = try values.decode(Bool.self, forKey: .learningEnabled)
            persistTopics = try values.decodeIfPresent(Bool.self, forKey: .persistTopics) ?? false
            enhancedLearning = try values.decodeIfPresent(Bool.self, forKey: .enhancedLearning) ?? false
            if enhancedLearning {
                separateScenarios = try values.decodeIfPresent(Bool.self, forKey: .separateScenarios) ?? false
            }
            diagnosticsEnabled = values.contains(.diagnosticsEnabled)
                ? try values.decode(Bool.self, forKey: .diagnosticsEnabled) : true
            if diagnosticsEnabled {
                captureChoices = try values.decodeIfPresent(Bool.self, forKey: .captureChoices) ?? false
            }
        }

        var fixedPageSize: Int? {
            get { automaticSizing ? nil : pageSize }
            set {
                automaticSizing = newValue == nil
                if let newValue { pageSize = min(9, max(5, newValue)) }
            }
        }
    }

    private var options = Options()
    private let directory: URL?
    private var canWriteOptions = true
    private var canWritePhrases = true
    public private(set) var phrases: [UserPhrase] = []
    private(set) var isUpdating = false
    public var canEditCandidates: Bool { !isUpdating && canWritePhrases }
    public internal(set) var errorMessage: String?
    @ObservationIgnored public var onChange: (() -> Void)?
    @ObservationIgnored public var onPhraseAdded: ((String) -> Void)?
    @ObservationIgnored public var clearLearning: (() -> Void)?
    @ObservationIgnored public var loadDiagnostics: (@MainActor () async throws -> DiagnosticsReport)?
    @ObservationIgnored public var clearDiagnostics: (@MainActor () async throws -> Void)?
    @ObservationIgnored public var loadChoices: (@MainActor () async throws -> [String])?
    @ObservationIgnored public var clearChoices: (@MainActor () async throws -> Void)?

    public var pageSize: Int {
        get { options.pageSize }
        set { fixedPageSize = newValue }
    }

    public var automaticSizing: Bool {
        get { options.automaticSizing }
        set { set(\.automaticSizing, newValue) }
    }

    // Apply the mode and limit as a single write and a single engine refresh.
    var fixedPageSize: Int? {
        get { options.fixedPageSize }
        set { set(\.fixedPageSize, newValue) }
    }

    public var chinesePunctuation: Bool {
        get { options.chinesePunctuation }
        set { set(\.chinesePunctuation, newValue) }
    }

    public var correctionEnabled: Bool {
        get { options.correctionEnabled }
        set { set(\.correctionEnabled, newValue) }
    }

    public var showPredictions: Bool {
        get { options.showPredictions }
        set { set(\.showPredictions, newValue) }
    }

    public var qwenAvailable = false
    // Transient process status is never written to preferences.json.
    public var qwenStatus: String?

    public var localQwenEnabled: Bool {
        get { options.localQwenEnabled }
        set { set(\.localQwenEnabled, newValue) }
    }

    public var learningEnabled: Bool {
        get { options.learningEnabled }
        set { set(\.learningEnabled, newValue) }
    }

    public var persistTopics: Bool {
        get { options.persistTopics }
        set {
            guard options.learningEnabled || !newValue else { return }
            set(\.persistTopics, newValue)
        }
    }

    public var enhancedLearning: Bool {
        get { options.enhancedLearning }
        set {
            guard options.learningEnabled || !newValue else { return }
            set(\.enhancedLearning, newValue)
        }
    }

    public var separateScenarios: Bool {
        get { options.separateScenarios }
        set {
            guard (options.learningEnabled && options.enhancedLearning) || !newValue else { return }
            set(\.separateScenarios, newValue)
        }
    }

    public func reportLearningError(_ message: String) { errorMessage = message }

    public var diagnosticsEnabled: Bool {
        get { options.diagnosticsEnabled }
        set { set(\.diagnosticsEnabled, newValue) }
    }

    public var captureChoices: Bool {
        get { options.captureChoices }
        set { set(\.captureChoices, options.diagnosticsEnabled && newValue) }
    }

    public func reportDiagnosticsError(_ message: String) {
        errorMessage = message
    }

    var canEnableAllLocalFeatures: Bool {
        directory != nil && canWriteOptions && options != options.withAllLocalFeatures
    }

    func enableAllLocalFeatures() {
        guard canEnableAllLocalFeatures else { return }
        set(\.self, options.withAllLocalFeatures)
    }

    /// A trial can change typing options without reading or writing the user's
    /// preferences, personal dictionary, or learning and diagnostics settings.
    public static func preview() -> PreferenceStore {
        PreferenceStore(inMemory: Options(enableLocalFeatures: false))
    }

    private init(inMemory options: Options) {
        self.options = options
        directory = nil
    }

    public convenience init() {
        self.init(directory: URL.applicationSupportDirectory.appending(path: "keyboard", directoryHint: .isDirectory))
    }

    public init(directory: URL) {
        self.directory = directory
        do {
            let url = directory.appending(path: "preferences.json")
            options = try Self.load(Options.self, from: url) ?? Options()
        } catch {
            canWriteOptions = false
            // An unreadable preferences file may contain an explicit opt-out.
            options = Options(enableLocalFeatures: false)
            errorMessage = "无法读取 preferences.json，已暂停个人学习、千问增强和诊断，其他选项暂用默认设置。\n\(error.localizedDescription)"
        }
        do {
            phrases = try Self.load([UserPhrase].self, from: directory.appending(path: "phrases.json")) ?? []
        } catch {
            canWritePhrases = false
            errorMessage = "\(PhraseError.unavailable.localizedDescription)\n\(error.localizedDescription)"
        }
    }

    private static func load<T: Decodable>(_ type: T.Type, from url: URL) throws -> T? {
        do { return try JSONDecoder().decode(type, from: Data(contentsOf: url)) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    private nonisolated static func save<T: Encodable>(_ value: T, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }

    private func set<T>(_ path: WritableKeyPath<Options, T>, _ value: T) {
        guard canWriteOptions else {
            errorMessage = "无法读取 preferences.json。为保护原文件，已暂停修改设置。"
            return
        }
        var updated = options
        updated[keyPath: path] = value
        // A single write and callback prevent capture from outliving the
        // parent switch, even momentarily. Re-enabling requires fresh consent.
        if !updated.diagnosticsEnabled { updated.captureChoices = false }
        if !updated.enhancedLearning { updated.separateScenarios = false }
        guard updated != options else { return }
        do {
            if let directory {
                try Self.save(updated, to: directory.appending(path: "preferences.json"))
            } else if updated.learningEnabled || updated.diagnosticsEnabled || updated.localQwenEnabled {
                return
            }
        } catch {
            // Failed writes must never start collecting data. A request to
            // stop takes effect immediately, even on a read-only volume.
            guard (options.localQwenEnabled && !updated.localQwenEnabled)
                || (options.showPredictions && !updated.showPredictions)
                || (options.learningEnabled && !updated.learningEnabled)
                || (options.persistTopics && !updated.persistTopics)
                || (options.enhancedLearning && !updated.enhancedLearning)
                || (options.separateScenarios && !updated.separateScenarios)
                || (options.diagnosticsEnabled && !updated.diagnosticsEnabled)
                || (options.captureChoices && !updated.captureChoices) else {
                errorMessage = "无法保存设置。\n\(error.localizedDescription)"
                return
            }
            errorMessage = "本次已停用对应功能，但无法保存设置。下次启动时请重新确认。\n\(error.localizedDescription)"
        }
        options = updated
        onChange?()
    }

    func save(_ phrase: UserPhrase, replacing original: UserPhrase?) async throws {
        _ = try await update { existing in
            if original == phrase { return (existing, ()) }
            guard !existing.contains(phrase) else { throw PhraseError.duplicate }
            var result = existing
            if let original, let index = result.firstIndex(of: original) {
                result[index] = phrase
            } else {
                result.insert(phrase, at: 0)
            }
            return (result, ())
        }
        if original != phrase { onPhraseAdded?(phrase.text) }
    }

    /// A confirmed candidate deletion covers every spelling of the same
    /// text, including imported entries. Never race a dictionary import.
    public func removePhrases(matching text: String) throws {
        guard let directory else { return }
        guard canWritePhrases else { throw PhraseError.unavailable }
        guard !isUpdating else { throw PhraseError.busy }
        guard phrases.contains(where: { $0.text == text }) else { return }
        let remaining = phrases.filter { $0.text != text }
        try Self.save(remaining, to: directory.appending(path: "phrases.json"))
        phrases = remaining
        onChange?()
    }

    func remove(_ selected: Set<UserPhrase>) async throws {
        _ = try await update { ($0.filter { !selected.contains($0) }, ()) }
    }

    func importFile(_ url: URL) async throws -> ImportReport {
        try await update { existing in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return try PhraseFile.merge(Data(contentsOf: url), into: existing)
        }
    }

    /// An input method must keep processing keystrokes while a large dictionary is imported.
    /// Publish the new snapshot only after its atomic write succeeds.
    private func update<Report: Sendable>(
        _ change: @escaping @Sendable ([UserPhrase]) throws -> ([UserPhrase], Report)
    ) async throws -> Report {
        guard let directory, canWritePhrases else { throw PhraseError.unavailable }
        guard !isUpdating else { throw PhraseError.busy }
        isUpdating = true
        defer { isUpdating = false }
        let url = directory.appending(path: "phrases.json")
        let (updated, report) = try await Task.detached(priority: .userInitiated) { [phrases] in
            let (next, report) = try change(phrases)
            guard next != phrases else { return (Optional<[UserPhrase]>.none, report) }
            try Self.save(next, to: url)
            return (Optional(next), report)
        }.value
        if let updated {
            phrases = updated
            onChange?()
        }
        return report
    }
}
