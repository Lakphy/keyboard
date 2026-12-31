import AppKit
import KeyboardDiagnostics
import OSLog
import SwiftUI
import KeyboardPinyin
import KeyboardEnglish
import KeyboardPreferences

@MainActor final class Runtime {
    static var shared: Runtime!
    let preferences: PreferenceStore
    let diagnostics: UsageRecorder
    private let qwen: (any LocalContinuationPredictor)?
    private(set) var predictor: (any LocalContinuationPredictor)?
    private let diagnosticsAllowed: Bool
    static let log = Logger(subsystem: "org.lakphy.inputmethod.keyboard", category: "runtime")
    let panel = CandidatePanel()
    let engine: PinyinEngine
    let english: EnglishEngine
    let learning: LearningStore
    private let continuationFile: URL
    private let profileFile: URL
    private var persistence: Bool?
    private var personalization: (enabled: Bool, scenarios: Bool)?
    private weak var learningOwner: InputSession?
    private(set) var learningRevision: UInt64 = 0
    private var settings: NSWindow?
    private var rebuild: Task<Void, Never>?
    private var lastPhrases: [UserPhrase] = []

    init(lexicon: Lexicon, testMode: Bool = false, englishVocabulary: URL? = nil, testDirectory: URL? = nil,
         preview: Bool = false, resources: Bundle = .main, testPredictor: (any LocalContinuationPredictor)? = nil) {
        let directory = testDirectory ?? (testMode || preview
            ? URL.temporaryDirectory.appending(path: UUID().uuidString)
            : URL.applicationSupportDirectory.appending(path: "keyboard", directoryHint: .isDirectory))
        self.diagnosticsAllowed = !preview && (!testMode || testDirectory != nil)
        let build = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
        diagnostics = UsageRecorder(directory: directory, build: build)
        preferences = preview ? .preview() : PreferenceStore(directory: directory)
        qwen = testMode || preview ? testPredictor : LocalQwen.shared
        preferences.qwenAvailable = qwen?.isAvailable == true
        if let model = qwen as? LocalQwen {
            model.stateChanged = { [weak preferences] state in
                preferences?.qwenStatus = switch state {
                case .idle: "千问已休眠，继续输入中文时自动唤醒。"
                case .warming: "千问正在后台预热，可以直接打字。"
                case .ready: "千问已就绪，正在本机运行。"
                case .unavailable: "千问暂时不可用，已切回基础候选，稍后自动重试。"
                }
            }
        }
        learning = LearningStore(url: directory.appending(path: "learned.json"))
        continuationFile = directory.appending(path: "continuations.json")
        profileFile = directory.appending(path: "topic-profiles.json")
        engine = PinyinEngine(lexicon: lexicon, learning: learning)
        if !preview {
            do { try engine.candidatePreferences.open(in: directory) }
            catch { preferences.reportLearningError("无法读取候选词偏好，已暂停右键编辑。请检查数据目录。") }
        }
        if let model = resources.url(forResource: "contexts", withExtension: "kbl") {
            engine.languageModel = try? AssociationModel(url: model)
            if !engine.loadContextModel(in: model.deletingLastPathComponent()) {
                Self.log.error("Long-context model unavailable")
            }
        }
        let vocabulary = englishVocabulary ?? resources.url(forResource: "english", withExtension: "txt")
        english = EnglishEngine(vocabulary: vocabulary.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            ?? "hello help world keyboard Swift SwiftUI Apple GitHub")
        if !testMode {
            Task.detached(priority: .userInitiated) { [log = Self.log] in
                if !PinyinEngine.hasEmojiData { log.error("Emoji index unavailable") }
            }
            Task { [weak self] in
                let words = await Task.detached(priority: .utility) {
                    try? EnglishDictionary(contentsOf: URL(filePath: "/usr/share/dict/words"))
                }.value
                if words == nil { Self.log.info("System English dictionary unavailable, using built-in completions") }
                self?.english.dictionary = words
            }
        }
        if let url = resources.url(forResource: "characters", withExtension: "tsv") {
            // Keep startup and first key handling independent of optional metadata.
            Task { [weak self] in
                let catalog = await Task.detached(priority: .utility) { try? CharacterCatalog(url: url) }.value
                if catalog == nil { Self.log.error("Character metadata failed to load") }
                self?.engine.catalog = catalog
            }
        }
        if let url = resources.url(forResource: "strokes", withExtension: "tsv") {
            Task { [weak self] in
                let index = await Task.detached(priority: .utility) { try? StrokeIndex(url: url) }.value
                if index == nil { Self.log.error("Stroke index failed to load") }
                self?.engine.strokes = index
            }
        }
        panel.animationsEnabled = !testMode
        preferences.onChange = { [weak self] in self?.reload() }
        preferences.onPhraseAdded = { [weak self] text in
            guard let self, engine.candidatePreferences.isBlocked(text) else { return }
            do { try engine.candidatePreferences.allow(text) }
            catch { preferences.reportLearningError("无法恢复已删除的候选词，请检查数据目录的写入权限。") }
        }
        preferences.clearLearning = { [weak self] in self?.clearLearning() }
        reload()
        if self.diagnosticsAllowed { configureDiagnostics() }
    }

    private func configureDiagnostics() {
        diagnostics.onFailure = { [weak preferences] in preferences?.reportDiagnosticsError($0) }
        preferences.loadDiagnostics = { [diagnostics] in
            let report = try await diagnostics.report()
            return try await Task.detached(priority: .utility) {
                DiagnosticsReport(summary: report.summary, json: try report.json(), metrics: [
                    .init(label: "完整选词", value: String(report.count(.selection))),
                    .init(label: "首字母首选占比", value: report.firstInitials),
                    .init(label: "续词采用率", value: report.adoption)
                ])
            }.value
        }
        preferences.clearDiagnostics = { [diagnostics] in try await diagnostics.clear() }
        preferences.loadChoices = { [diagnostics] in try await diagnostics.choices().map(\.description) }
        preferences.clearChoices = { [diagnostics] in try await diagnostics.clear(onlyChoices: true) }

        diagnostics.record(.launch)
        guard let model = engine.languageModel else {
            diagnostics.record(.missingModel)
            Self.log.error("Association model unavailable")
            return
        }
        let availability: [(Bool, UsageEvent)] = [(model.hasInitials, .missingInitials), (model.hasTopics, .missingTopics),
                                                  (model.hasWordLinks, .missingLinks), (model.hasWrittenLinks, .missingWrittenLinks),
                                                  (model.hasContinuations, .missingContinuations),
                                                  (model.hasInitialsGrammar, .missingInitialsGrammar),
                                                  (engine.hasContinuationScorer, .missingContinuationScorer),
                                                  (model.hasInitialsExpert, .missingInitialsExpert),
                                                  (engine.hasWordMixer, .missingWordMixer)]
        for (loaded, event) in availability where !loaded {
            diagnostics.record(event)
            Self.log.error("Missing model resource: \(event.rawValue, privacy: .public)")
        }
    }

    func flushLearning() {
        engine.flushAdaptation()
        engine.flushPersonalization()
        learning.flush()
        engine.continuationMemory?.flush()
    }

    // Multiple IMK clients share the same engine. Even two fields in the
    // same application must not form an adjacent pair for term discovery.
    func bindLearning(to session: InputSession, scenario: InputScenario) {
        if learningOwner !== session || engine.scenario != scenario {
            engine.resetPersonalContext()
            learningOwner = session
            engine.scenario = scenario
        }
    }

    func endLearning(for session: InputSession) {
        guard learningOwner === session else { return }
        resetPersonalContext()
    }

    private func resetPersonalContext() {
        learningOwner = nil
        engine.scenario = .general
        engine.resetPersonalContext()
    }

    func deleteCandidate(_ text: String) throws {
        try engine.deleteCandidate(text, continuationFile: continuationFile)
        learningRevision &+= 1
        resetPersonalContext()
        if diagnosticsAllowed { diagnostics.forget(text) }
        // Unlike routine learning, finish the confirmed removal before
        // returning control to the editor, including outstanding writes.
        flushLearning()
        if diagnosticsAllowed { diagnostics.flush() }
        do { try preferences.removePhrases(matching: text) }
        catch { preferences.reportLearningError("已屏蔽此词，但未能删除同名用户词条。请在用户词库中检查。\n\(error.localizedDescription)") }
    }

    private func clearLearning() {
        learningRevision &+= 1
        panel.dismissPredictions()
        resetPersonalContext()
        learning.clear()
        do { try engine.candidatePreferences.clearDemotions() }
        catch { preferences.reportLearningError("无法清除手动降权记录，请检查数据目录的写入权限。") }
        do { try engine.clearAdaptation() }
        catch { preferences.reportLearningError("无法删除本机的跨会话偏好，请检查数据目录的写入权限。") }
        do { try engine.clearPersonalization() }
        catch { preferences.reportLearningError("无法删除增强学习或场景记录，请检查数据目录的写入权限。") }
        if let memory = engine.continuationMemory {
            memory.clear()
        } else if let attrs = try? FileManager.default.attributesOfItem(atPath: continuationFile.path),
                  attrs[.type] as? FileAttributeType == .typeRegular {
            // An explicit deletion while disabled must not deserialize the file.
            do { try FileManager.default.removeItem(at: continuationFile) }
            catch { Self.log.error("Failed to remove continuation memory") }
        }
    }

    private func reload() {
        engine.correctionEnabled = preferences.correctionEnabled
        if diagnosticsAllowed {
            diagnostics.configure(enabled: preferences.diagnosticsEnabled, captureChoices: preferences.captureChoices)
        }
        if !preferences.showPredictions { panel.dismissPredictions() }
        let next = preferences.localQwenEnabled && preferences.showPredictions && preferences.qwenAvailable ? qwen : nil
        if next !== predictor {
            learningRevision &+= 1
            panel.dismissPredictions()
            predictor?.stop()
            predictor = next
            next?.prewarm()
        }
        if persistence != preferences.persistTopics {
            if persistence != nil {
                learningRevision &+= 1
                panel.dismissPredictions()
            }
            persistence = preferences.persistTopics
            do { try engine.configureAdaptation(file: profileFile, persist: preferences.persistTopics) }
            catch { preferences.reportLearningError("已停用跨会话偏好，但无法删除原文件。请检查写入权限后清除学习记录。") }
        }
        if personalization?.enabled != preferences.enhancedLearning
            || personalization?.scenarios != preferences.separateScenarios {
            if personalization != nil {
                learningRevision &+= 1
                panel.dismissPredictions()
                resetPersonalContext()
            }
            personalization = (preferences.enhancedLearning, preferences.separateScenarios)
            do {
                try engine.configurePersonalization(directory: profileFile.deletingLastPathComponent(),
                                                    enabled: preferences.enhancedLearning,
                                                    scenarios: preferences.separateScenarios)
            } catch {
                preferences.reportLearningError("无法更新本机的增强学习或场景文件，请检查数据目录的读写权限。")
            }
        }
        if engine.learningEnabled != preferences.learningEnabled {
            learningRevision &+= 1
            panel.dismissPredictions()
            resetPersonalContext()
            // Drain previously confirmed pairs before detaching the writer.
            // While disabled no continuation file is opened or consulted.
            engine.continuationMemory?.flush()
            if !preferences.learningEnabled { engine.learningEnabled = false }
            engine.continuationMemory = preferences.learningEnabled ? ContinuationMemory(url: continuationFile) : nil
            engine.learningEnabled = preferences.learningEnabled
        }
        let phrases = preferences.phrases
        guard phrases != lastPhrases else { return }
        lastPhrases = phrases
        rebuild?.cancel()
        if phrases.count < 2000 {
            engine.personal = PersonalDictionary(phrases.map { ($0.code, $0.text) })
            return
        }
        rebuild = Task { [weak self] in
            let overlay = await Task.detached(priority: .userInitiated) {
                PersonalDictionary(phrases.map { ($0.code, $0.text) })
            }.value
            guard !Task.isCancelled else { return }
            self?.engine.personal = overlay
        }
    }

    func showSettings() {
        let available = qwen?.isAvailable == true
        if preferences.qwenAvailable != available {
            preferences.qwenAvailable = available
            reload()
        }
        if settings == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: PreferencesView(store: preferences)))
            window.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            window.title = "keyboard 设置"
            window.contentMinSize = NSSize(width: 520, height: 420)
            window.setContentSize(NSSize(width: 590, height: 500))
            window.isReleasedWhenClosed = false
            window.center()
            window.setFrameAutosaveName("keyboardSettings")
            settings = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settings?.makeKeyAndOrderFront(nil)
    }
}
