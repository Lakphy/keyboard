import AppKit
import KeyboardCore
import KeyboardDiagnostics
import KeyboardPinyin
import Testing
@testable import keyboard

struct PredictionActionTests {
    @Test func passiveRowLeavesOrdinaryEditorKeysAlone() {
        func action(_ key: InputKey, selected: Int? = nil) -> PredictionAction? {
            PredictionAction.resolve(key, selection: selected, count: 3)
        }
        let keys: [InputKey] = [.enter, .space, .backspace, .deleteForward, .character("1"),
                               .character("."), .move(1), .move(-1), .toggleExpansion, .page(-1),
                               .previousTone, .character("a"), .character("A")]
        for key in keys { #expect(action(key) == nil) }
        #expect(action(.cancel) == .dismiss)
        #expect(action(.cycleTone) == .highlight(0))
        #expect(action(.select(2)) == .commit(2))
        #expect(action(.select(3)) == nil)
        #expect(action(.cycleTone, selected: 2) == .highlight(0))
        #expect(action(.move(1), selected: 0) == .highlight(1))
        #expect(action(.enter, selected: 1) == .commit(1))
        #expect(action(.space, selected: 2) == .commit(2))
        #expect(action(.character("2"), selected: 0) == .commit(1))
        #expect(action(.character("4"), selected: 0) == nil)
        #expect(action(.character("n"), selected: 0) == nil)
        #expect(PredictionAction.resolve(.cycleTone, selection: nil, count: 0) == nil)
    }
}

// Supplies selection coordinates only. There is no surrounding-text API.
@MainActor private final class PredictionClient: TextClient {
    var selection = NSRange(location: 0, length: 0)
    var markedSelection = insertion
    var secureInput = false
    var rejectInsert = false
    var scenario: InputScenario = .general
    private(set) var scenarioLookups = 0
    var inputScenario: InputScenario {
        scenarioLookups += 1
        return scenario
    }
    var onCaretRead: (() -> Void)?
    private var rect = NSRect.zero
    var caretRect: NSRect {
        get { onCaretRead?(); return rect }
        set { rect = newValue }
    }
    let clientLevel = 0
    let followsDigit: Bool? = nil
    private(set) var inserted = ""
    func mark(_ text: NSAttributedString, caret: Int) {
        let offset = markedSelection.location == NSNotFound ? selection.location : markedSelection.location
        markedSelection = text.length == 0 ? insertion : NSRange(location: offset, length: text.length)
        selection = NSRange(location: offset + caret, length: 0)
    }
    func insert(_ text: String) {
        if !rejectInsert { inserted += text }
        selection = NSRange(location: inserted.utf16.count, length: 0)
        markedSelection = insertion
    }
}

/// Simulate a decoder that cannot interrupt an already submitted GPU command.
@MainActor private final class TestPredictor: LocalContinuationPredictor {
    let isAvailable = true
    var isReady = false
    var hold = false
    var requests: [String] = []
    private(set) var budgets: [Duration] = []
    private(set) var fallback: [String] = []
    private(set) var cancelledOnReturn: [Bool] = []
    var isWaiting: Bool { pending != nil }
    private var pending: CheckedContinuation<Void, Never>?
    func prewarm() { isReady = true }
    func stop() { isReady = false; release() }
    func release() {
        hold = false
        pending?.resume()
        pending = nil
    }
    var scores: [String: Double] = [:]
    func forecast(after context: String, candidates: [String], protectedPrefix: Int, timeout: Duration) async -> LocalForecast {
        requests.append(context)
        budgets.append(timeout)
        fallback = candidates
        if hold { await withCheckedContinuation { pending = $0 } }
        cancelledOnReturn.append(Task.isCancelled)
        return LocalForecast(words: ["模型已返回"], scores: scores)
    }
}

/// Only advance model time when the test asks. Even a cold dictionary lookup
/// or a busy CI main actor cannot consume the scoring budget. Every job is
/// either running, sleeping until a virtual deadline, or held by the decoder.
@MainActor private final class ManualPredictionScheduler: PredictionScheduler {
    private let predictor: TestPredictor
    private(set) var now = ContinuousClock.now
    private var jobs = 0
    private var sleepers: [UUID: (ContinuousClock.Instant, CheckedContinuation<Void, Never>)] = [:]

    init(_ predictor: TestPredictor) { self.predictor = predictor }

    func schedule(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        jobs += 1
        return Task {
            defer { jobs -= 1 }
            await work()
        }
    }

    func sleep(until deadline: ContinuousClock.Instant) async throws {
        try Task.checkCancellation()
        guard now < deadline else { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { sleepers[id] = (deadline, $0) }
        } onCancel: {
            Task { @MainActor [weak self] in self?.wake(id) }
        }
        try Task.checkCancellation()
    }

    private func wake(_ id: UUID) {
        sleepers.removeValue(forKey: id)?.1.resume()
    }

    func advance(by milliseconds: Int) async throws {
        now += .milliseconds(milliseconds)
        for (id, waiter) in sleepers where waiter.0 <= now { wake(id) }
        try await waitUntil { jobs == sleepers.count + (predictor.isWaiting ? 1 : 0) }
    }

    func finish() async throws {
        try await waitUntil { jobs == 0 }
    }

    private func waitUntil(_ ready: () -> Bool) async throws {
        // The real clock is a deadlock watchdog only. Returning from a mock
        // request is insufficient: the caller must also finish consuming it.
        let watchdog = ContinuousClock.now + .seconds(5)
        while !ready() && ContinuousClock.now < watchdog {
            try Task.checkCancellation()
            await Task.yield()
        }
        try #require(ready(), "Prediction tasks stalled: \(jobs) jobs, \(sleepers.count) sleepers, model waiting: \(predictor.isWaiting)")
    }
}

@Suite(.serialized)
@MainActor struct PredictionSessionTests {
    private let editor = PredictionClient()
    private let predictor = TestPredictor()
    private let runtime: Runtime
    private let session: InputSession
    private let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)

    init() throws {
        _ = NSApplication.shared
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Lexicon.build(tsv: """
            jin tian\t今天\t950
            jin\t今\t650
            tian\t天\t800
            tian\t田\t500
            tian qi\t天气\t950
            mi ma\t密码\t940
            pan yan\t攀岩\t950
            bei jing\t北京\t45000
            bei jing\t背景\t1500
            bei\t北\t1000
            jing\t京\t1000
            sheng ri kuai le\t生日快乐\t950
            """, to: file)
        runtime = try Runtime(lexicon: Lexicon(url: file), testMode: true, testDirectory: directory,
                              testPredictor: predictor)
        runtime.panel.alphaValue = 0.001
        runtime.panel.ignoresMouseEvents = true
        session = InputSession(client: editor, runtime: runtime)
        let screen = try #require(NSScreen.main)
        editor.caretRect = NSRect(x: screen.frame.midX, y: screen.frame.midY, width: 1, height: 20)
    }

    @Test func delayedPlacementCoalescesAndCannotResurrectRetiredSpelling() async throws {
        guard NSScreen.screens.count == 1 else { return }
        let client = InputSession(client: editor, runtime: runtime, deferPresentation: true)
        let panel = runtime.panel
        defer { editor.onCaretRead = nil; client.hide() }
        var reads = 0
        editor.onCaretRead = { reads += 1 }
        for c in "jintian" { client.send(.character(c)) }
        #expect(reads == 0 && client.composition.visibleDigitCount > 0)
        client.send(.character("1"))
        #expect(editor.inserted == "今天")
        try await Task.sleep(for: .milliseconds(45))
        #expect(reads == 0 && !panel.isVisible)

        for c in "tian" { client.send(.character(c)) }
        client.send(.toggleExpansion)
        let moved = NSRect(x: editor.caretRect.minX - 75, y: editor.caretRect.minY, width: 2, height: 20)
        editor.caretRect = moved
        reads = 0
        try await Task.sleep(for: .milliseconds(60))
        let visible = try #require(NSScreen.main?.visibleFrame.insetBy(dx: 5, dy: 5))
        #expect(reads == 1 && panel.isVisible)
        #expect(panel.frame == CandidatePosition.frame(size: panel.frame.size, caret: moved, visible: visible))

        client.send(.cancel)
        client.hide()
        editor.onCaretRead = { [weak client] in client?.hide() }
        client.send(.character("j"))
        try await Task.sleep(for: .milliseconds(45))
        #expect(!panel.isVisible)
    }

    private func enableModel() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        runtime.engine.languageModel = try AssociationModel(url: root.appending(path: "Data/Language/contexts.kbl"))
    }

    private func confirm(in target: InputSession? = nil) {
        type("jintian", into: target)
        (target ?? session).send(.space)
    }

    private func offer() async throws -> [String] {
        confirm()
        for _ in 0..<50 {
            if runtime.panel.predictions(for: session) != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let strip = try #require(runtime.panel.predictions(for: session))
        #expect(strip.selection == nil)
        #expect(!session.composition.isActive)
        #expect(strip.cells.map(\.number) == Array(1...strip.cells.count))
        return strip.cells.map(\.text)
    }

    private func tab(_ flags: NSEvent.ModifierFlags = []) throws -> Bool {
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: 0, windowNumber: 0, context: nil, characters: "\t",
            charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
        return session.handle(key)
    }

    @Test func contextIsBoundedAndStopsAtEditingBoundaries() {
        defer { session.hide() }
        for _ in 0..<25 { confirm() }
        #expect(session.composition.context == String(repeating: "今天", count: 24))
        #expect(session.send(.character(",")))
        #expect(session.composition.context.isEmpty)
        for key: InputKey in [.move(-1), .backspace, .space, .enter, .character("2")] {
            confirm()
            #expect(!session.send(key))
            #expect(session.composition.context.isEmpty)
        }
        confirm()
        editor.selection = NSRange(location: 0, length: 1)
        session.send(.character("j"))
        #expect(session.composition.context.isEmpty)
        session.send(.cancel)
        confirm()
        session.commitRaw()
        #expect(session.composition.context.isEmpty)
    }

    @Test func predictionsUseExplicitFocusAndCanChainWithoutMarkingText() async throws {
        defer { session.hide() }
        try enableModel()
        let words = try await offer()
        #expect(try tab())
        #expect(runtime.panel.predictions(for: session)?.selection == 0)
        #expect(editor.inserted == "今天")
        #expect(session.send(.character("1")))
        #expect(editor.inserted == "今天" + words[0])
        #expect(session.composition.context == editor.inserted)
        session.hide()
        let next = try await offer()
        #expect(session.send(.select(0)))
        #expect(editor.inserted == "今天" + words[0] + "今天" + next[0])
    }

    @Test func typingAndCursorMovesInvalidateOldSuggestions() async throws {
        defer { session.hide() }
        try enableModel()
        confirm()
        #expect(try !tab())
        _ = try await offer()
        #expect(session.send(.character("j")))
        #expect(session.composition.context == "今天")
        #expect(runtime.panel.predictions(for: session) == nil)
        session.send(.cancel)
        _ = try await offer()
        editor.selection = NSRange(location: 0, length: 0)
        #expect(try !tab())
        #expect(!runtime.panel.isVisible)
        #expect(session.composition.context.isEmpty)
        // The test client always appends. Restore a valid insertion point so
        // the next commit can be verified as adjacent to its marked text.
        editor.selection.location = editor.inserted.utf16.count
        _ = try await offer()
        #expect(try !tab(.shift))
        #expect(!runtime.panel.isVisible)
    }

    @Test func pendingPredictionCannotTakeOverAnotherController() async throws {
        defer { session.hide() }
        try enableModel()
        confirm()
        let otherEditor = PredictionClient()
        let other = InputSession(client: otherEditor, runtime: runtime)
        defer { other.hide() }
        other.send(.character("j"))
        try await Task.sleep(for: .milliseconds(240))
        #expect(runtime.panel.isVisible)
        #expect(runtime.panel.predictions(for: session) == nil)
        #expect(other.composition.context.isEmpty)
        #expect(try !tab())
        #expect(runtime.panel.isVisible)
    }

    private func modelSession() throws -> (InputSession, ManualPredictionScheduler) {
        try enableModel()
        #expect(runtime.predictor === predictor && predictor.isReady)
        let clock = ManualPredictionScheduler(predictor)
        return (InputSession(client: editor, runtime: runtime, predictionScheduler: clock), clock)
    }

    @Test func emojiFollowTheTextWinnerWithoutEnteringTheLocalScorer() async throws {
        let (target, clock) = try modelSession()
        defer { target.hide(); predictor.stop(); cleanup() }
        type("shengrikuaile", into: target)
        #expect(target.composition.candidates.prefix(3).map(\.text) == ["生日快乐", "🎂", "🎉"])
        target.send(.space)
        try await clock.advance(by: 90)
        #expect(predictor.requests == ["生日快乐"])
        #expect(!predictor.fallback.isEmpty)
        #expect(predictor.fallback.allSatisfy { $0.unicodeScalars.allSatisfy { $0.properties.isIdeographic } })
        try await clock.advance(by: 65)
        let row = try #require(runtime.panel.predictions(for: target))
        #expect(row.cells.map(\.text) == ["模型已返回", "🎂", "🎉"])
        #expect(target.send(.cycleTone))
        #expect(target.send(.character("3")))
        #expect(editor.inserted == "生日快乐🎉")
        #expect(target.composition.context.isEmpty)
    }

    @Test func aSlowLocalModelNeverHoldsUpTheRowOrReplacesItLater() async throws {
        let (target, clock) = try modelSession()
        defer { target.hide(); predictor.stop(); cleanup() }
        predictor.hold = true
        confirm(in: target)
        confirm(in: target)
        try await clock.advance(by: 89)
        #expect(predictor.requests.isEmpty)
        try await clock.advance(by: 1)
        try #require(predictor.isWaiting && predictor.requests == ["今天今天"])
        #expect(predictor.budgets == [.milliseconds(65)])
        try await clock.advance(by: 64)
        #expect(runtime.panel.predictions(for: target) == nil)
        try await clock.advance(by: 1)
        let original = try #require(runtime.panel.predictions(for: target))
        let words = original.cells.map(\.text)
        try #require(!words.isEmpty && predictor.isWaiting && predictor.cancelledOnReturn.isEmpty)
        #expect(original.selection == nil && !target.composition.isActive)
        #expect(original.cells.map(\.number) == Array(1...words.count))
        #expect(words == Array(predictor.fallback.prefix(words.count)))
        predictor.release()
        try await clock.finish()
        #expect(predictor.cancelledOnReturn == [true])
        #expect(runtime.panel.predictions(for: target)?.cells.map(\.text) == words)

        // A timely result on the next commit must still be usable.
        confirm(in: target)
        try await clock.advance(by: 90)
        #expect(predictor.cancelledOnReturn == [true, false])
        #expect(runtime.panel.predictions(for: target) == nil)
        try await clock.advance(by: 65)
        #expect(runtime.panel.predictions(for: target)?.cells.map(\.text) == ["模型已返回"])
        runtime.preferences.localQwenEnabled = false
        #expect(runtime.predictor == nil && !predictor.isReady)
        #expect(runtime.panel.predictions(for: target) == nil)
    }

    @Test(arguments: [139, 140, 155, 300])
    func lateWakeRespectsMinimumScoringBudget(_ wake: Int) async throws {
        let (target, clock) = try modelSession()
        defer { target.hide(); predictor.stop(); cleanup() }
        confirm(in: target)
        confirm(in: target)
        // Simulate an overloaded main actor waking with 16 ms, 15 ms,
        // zero or negative time left. Only the first can admit a request.
        try await clock.advance(by: wake)
        if wake < 155 {
            #expect(runtime.panel.predictions(for: target) == nil)
            try await clock.advance(by: 155 - wake)
        }
        let row = try #require(runtime.panel.predictions(for: target))
        if wake == 139 {
            #expect(predictor.budgets == [.milliseconds(16)])
            #expect(row.cells.map(\.text) == ["模型已返回"])
        } else {
            #expect(predictor.requests.isEmpty)
            #expect(!row.cells.isEmpty && !row.cells.contains { $0.text == "模型已返回" })
        }
    }

    @Test func continuedTypingDiscardsAnInFlightLocalScore() async throws {
        let (target, clock) = try modelSession()
        defer { target.hide(); predictor.stop(); cleanup() }
        predictor.hold = true
        confirm(in: target)
        confirm(in: target)
        try await clock.advance(by: 90)
        try #require(predictor.isWaiting && predictor.requests == ["今天今天"])
        #expect(runtime.panel.predictions(for: target) == nil)
        #expect(target.send(.character("j")))
        predictor.release()
        // Both tasks must finish even if we never reach the display deadline.
        try await clock.finish()
        #expect(predictor.cancelledOnReturn.count == 1)
        try await clock.advance(by: 65)
        #expect(runtime.panel.predictions(for: target) == nil)
        #expect(target.composition.isActive && target.composition.raw == "j")
    }

    @Test func localModelRequiresConfirmedNonsensitiveAdjacentInputWithoutLearning() async throws {
        let (target, clock) = try modelSession()
        defer { target.hide(); predictor.stop(); cleanup() }
        runtime.preferences.learningEnabled = false
        confirm(in: target)
        confirm(in: target)
        editor.selection.location = 0
        try await clock.advance(by: 90)
        try await clock.advance(by: 65)
        #expect(predictor.requests.isEmpty)
        editor.selection.location = editor.inserted.utf16.count
        confirm(in: target)
        type("mima", into: target)
        target.send(.space)
        confirm(in: target)
        try await clock.advance(by: 90)
        try await clock.advance(by: 65)
        #expect(predictor.requests.isEmpty)
        target.hide()
        editor.secureInput = true
        confirm(in: target)
        confirm(in: target)
        try await clock.advance(by: 90)
        try await clock.advance(by: 65)
        #expect(predictor.requests.isEmpty)
    }

    @Test func unavailableCaretAndDismissedPanelDoNotTrapTab() async throws {
        defer { session.hide() }
        try enableModel()
        let rect = editor.caretRect
        editor.caretRect = .zero
        confirm()
        try await Task.sleep(for: .milliseconds(240))
        #expect(!runtime.panel.isVisible)
        #expect(try !tab())
        editor.caretRect = rect
        _ = try await offer()
        runtime.panel.dismissPredictions()
        #expect(try !tab())
        #expect(editor.inserted == "今天今天")
    }
}

extension PredictionSessionTests {
    private var continuationFile: URL { directory.appending(path: "continuations.json") }
    private var spellingFile: URL { directory.appending(path: "learned.json") }

    private func cleanup() {
        session.hide()
        runtime.flushLearning()
        runtime.diagnostics.flush()
        try? FileManager.default.removeItem(at: directory)
    }

    private func type(_ code: String, into target: InputSession? = nil) {
        for c in code { (target ?? session).send(.character(c)) }
    }

    private func learned(after context: String = "今天") -> [String] {
        runtime.engine.continuationMemory?.predictions(after: context, baseline: [], limit: 9) ?? []
    }

    @Test func onlyKnownBundleIdentifiersMapToBroadScenarios() {
        #expect(InputScenario.classify("com.apple.MobileSMS") == .chat)
        #expect(InputScenario.classify("com.tencent.xinWeChat") == .chat)
        #expect(InputScenario.classify("com.apple.dt.Xcode") == .development)
        #expect(InputScenario.classify("com.apple.TextEdit") == .document)
        #expect(InputScenario.classify("com.apple.Safari") == .browser)
        #expect(InputScenario.classify("com.apple.mail") == .mail)
        #expect(InputScenario.classify("com.apple.mail.other") == .general)
        #expect(InputScenario.classify(nil) == .general)
    }

    @Test func scenariosRespectParentSwitchesAndAreBoundToTheActiveInputSession() {
        defer { cleanup() }
        let settings = runtime.preferences
        settings.showPredictions = false
        settings.enhancedLearning = false
        settings.learningEnabled = false
        editor.scenario = .chat
        confirm()
        settings.learningEnabled = true
        confirm()
        settings.enhancedLearning = true
        confirm()
        #expect(editor.scenarioLookups == 0)
        settings.separateScenarios = true
        confirm()
        #expect(editor.scenarioLookups == 1 && runtime.engine.scenario == .chat)
        let otherClient = PredictionClient()
        otherClient.scenario = .development
        let other = InputSession(client: otherClient, runtime: runtime)
        defer { other.hide() }
        type("jintian", into: other)
        other.send(.space)
        #expect(otherClient.scenarioLookups == 1 && runtime.engine.scenario == .development)
        session.hide() // late deactivation from the former client
        #expect(runtime.engine.scenario == .development)
        confirm()
        #expect(runtime.engine.scenario == .chat)
        #expect(!session.composition.context.contains("今天今天"))
        settings.learningEnabled = false
        #expect(runtime.engine.scenario == .general)
        confirm()
        #expect(editor.scenarioLookups == 2)
    }

    @Test func oneSpellingCanLeadWithDifferentWordsInTwoEditors() throws {
        defer { cleanup() }
        let settings = runtime.preferences
        settings.showPredictions = false
        settings.learningEnabled = true
        settings.enhancedLearning = true
        settings.separateScenarios = true
        editor.scenario = .chat
        let otherClient = PredictionClient()
        otherClient.scenario = .development
        let other = InputSession(client: otherClient, runtime: runtime)
        defer { other.hide() }
        for (target, word) in [(session, "田"), (other, "天")] {
            for _ in 0..<3 {
                target.hide()
                type("tian", into: target)
                let index = try #require(target.composition.candidates.firstIndex { $0.text == word })
                target.send(.select(index))
            }
            target.hide()
        }
        // Reload the on-disk model. The latest global preference should not
        // displace the independently confirmed choice in the chat session.
        settings.learningEnabled = false
        settings.learningEnabled = true
        type("tian")
        #expect(session.composition.candidates.first?.text == "田")
        session.send(.cancel)
        type("tian", into: other)
        #expect(other.composition.candidates.first?.text == "天")
    }

    @Test func enhancedFilesRespectRevocationAndClearWhilePaused() {
        defer { cleanup() }
        let settings = runtime.preferences
        settings.showPredictions = false
        settings.learningEnabled = true
        settings.enhancedLearning = true
        settings.separateScenarios = true
        editor.scenario = .development
        let base = directory.appending(path: "personal-model.json")
        let scenes = directory.appending(path: "personal-scenarios.json")
        func train() {
            for _ in 0..<4 {
                session.hide()
                confirm()
                type("panyan")
                session.send(.space)
            }
            runtime.flushLearning()
        }
        func exists(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }
        train()
        #expect(exists(base) && exists(scenes))
        settings.learningEnabled = false
        settings.separateScenarios = false
        #expect(exists(base) && !exists(scenes))
        settings.enhancedLearning = false
        #expect(!exists(base) && exists(spellingFile))
        settings.learningEnabled = true
        settings.enhancedLearning = true
        train()
        #expect(exists(base) && !exists(scenes))
        settings.learningEnabled = false
        settings.clearLearning?()
        runtime.flushLearning()
        #expect(!exists(base) && !exists(scenes) && !exists(spellingFile))
    }

    @Test func secureInputDoesNotConsultScenarioOrPersonalSpelling() throws {
        defer { cleanup() }
        let settings = runtime.preferences
        settings.learningEnabled = true
        settings.enhancedLearning = true
        settings.separateScenarios = true
        editor.scenario = .document
        type("tian")
        let first = try #require(session.composition.candidates.first?.text)
        let second = try #require(session.composition.candidates.dropFirst().first?.text)
        session.send(.character("2"))
        #expect(runtime.engine.convert("tian").candidates.first?.text == second)
        session.hide()
        let previous = editor.scenarioLookups
        editor.secureInput = true
        type("tian")
        #expect(session.composition.candidates.first?.text == first)
        session.send(.space)
        #expect(editor.scenarioLookups == previous)
        #expect(!runtime.engine.suppressPersonalization)
        #expect(runtime.engine.convert("tian").candidates.first?.text == second)
    }

    private func beginPersonalizedSpelling() throws {
        runtime.preferences.showPredictions = false
        runtime.preferences.learningEnabled = true
        runtime.preferences.enhancedLearning = true
        type("tian")
        let index = try #require(session.composition.candidates.firstIndex { $0.text == "田" })
        session.send(.select(index))
        session.hide()
        type("tian")
        try #require(session.composition.candidates.first?.text == "田")
    }

    @Test func secureInputStartingDuringSpellingCannotCommitThePersonalizedHead() throws {
        defer { cleanup() }
        try beginPersonalizedSpelling()
        editor.secureInput = true
        session.send(.space)
        #expect(editor.inserted == "田天")
        #expect(runtime.engine.convert("tian").candidates.first?.text == "田")
        #expect(!runtime.engine.suppressPersonalization)
    }

    @Test func clearingDuringSpellingDropsTheOldRowAndCannotRelearnIt() throws {
        defer { cleanup() }
        try beginPersonalizedSpelling()
        runtime.preferences.clearLearning?()
        session.send(.select(0)) // stale click must not select a different word
        #expect(editor.inserted == "田")
        #expect(session.composition.raw == "tian")
        #expect(session.composition.candidates.first?.text == "天")
        session.send(.space)
        #expect(editor.inserted == "田天")
        runtime.flushLearning()
        #expect(!FileManager.default.fileExists(atPath: spellingFile.path))
        #expect(!FileManager.default.fileExists(atPath: directory.appending(path: "personal-model.json").path))
    }

    @Test func pausingLearningDuringSpellingRebuildsBeforeSpaceAndKeepsSavedChoice() throws {
        defer { cleanup() }
        try beginPersonalizedSpelling()
        runtime.preferences.learningEnabled = false
        session.send(.space)
        #expect(editor.inserted == "田天")
        runtime.preferences.learningEnabled = true
        type("tian")
        #expect(session.composition.candidates.first?.text == "田")
    }

    @Test func secureFocusLossRestoresOriginalKeysForAPartialSelection() throws {
        defer { cleanup() }
        try beginPersonalizedSpelling()
        type("jin")
        let row = session.composition.candidates
        let index = try #require(row.firstIndex { $0.consumed == 4 && $0.text == "田" })
        session.send(.select(index))
        try #require(session.composition.raw == "jin")
        editor.secureInput = true
        session.commitRaw()
        #expect(editor.inserted == "田tianjin")
    }

    private struct FeedbackSnapshot: Decodable {
        struct Item: Decodable {
            let word: String
            let mass: Double
        }
        let pages: [[String: [Item]]]
        var items: [Item] { pages.flatMap { $0.values }.flatMap { $0 } }
    }

    @Test func enhancedFeedbackRequiresConfirmedAlternativesEvenWithoutDiagnostics() throws {
        defer { cleanup() }
        let settings = runtime.preferences
        settings.diagnosticsEnabled = false
        settings.learningEnabled = true
        settings.enhancedLearning = true
        let file = directory.appending(path: "personal-model.json")
        editor.rejectInsert = true
        type("tian")
        session.send(.select(1))
        runtime.flushLearning()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        editor.rejectInsert = false
        type("tian")
        let first = try #require(session.composition.candidates.first?.text)
        let second = try #require(session.composition.candidates.dropFirst().first?.text)
        session.send(.character("2"))
        runtime.flushLearning()
        let items = try JSONDecoder().decode(FeedbackSnapshot.self, from: Data(contentsOf: file)).items
        #expect(items.contains { $0.word == first && $0.mass < 0 })
        #expect(items.contains { $0.word == second && $0.mass > 0 })
        #expect(!session.send(.backspace))
        runtime.flushLearning()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func onlyAnAcceptedContinuationCanRejectTheCurrentHead() async throws {
        defer { cleanup() }
        try enableModel()
        let settings = runtime.preferences
        settings.diagnosticsEnabled = false
        settings.learningEnabled = true
        settings.enhancedLearning = true
        let file = directory.appending(path: "personal-model.json")
        func items() throws -> [FeedbackSnapshot.Item] {
            runtime.flushLearning()
            return try JSONDecoder().decode(FeedbackSnapshot.self, from: Data(contentsOf: file)).items
        }
        let words = try await offer()
        try #require(words.count >= 2)
        #expect(try tab())
        #expect(session.send(.move(1)))
        #expect(!(try items()).contains { $0.mass < 0 })
        #expect(session.send(.space))
        let accepted = try items()
        #expect(accepted.contains { $0.word == words[0] && $0.mass < 0 })
        #expect(accepted.contains { $0.word == words[1] && $0.mass > 0 })
        #expect(!session.send(.backspace))
        #expect(!(try items()).contains { $0.mass < 0 })
    }

    @Test func learningPersistsOnlyEnabledPairsAndClearsEvenWhileDisabled() {
        defer { cleanup() }
        let settings = runtime.preferences
        #expect(settings.learningEnabled && runtime.engine.continuationMemory != nil)
        settings.learningEnabled = false
        #expect(runtime.engine.continuationMemory == nil)
        confirm()
        runtime.flushLearning()
        #expect(!FileManager.default.fileExists(atPath: continuationFile.path))
        settings.learningEnabled = true
        type("panyan")
        session.send(.space)
        #expect(learned().isEmpty) // previous context was typed before opting in
        session.hide()
        settings.showPredictions = false
        confirm()
        type("panyan")
        session.send(.space)
        #expect(learned() == ["攀岩"])
        settings.learningEnabled = false
        #expect(runtime.engine.continuationMemory == nil)
        #expect(FileManager.default.fileExists(atPath: continuationFile.path))
        #expect(runtime.engine.predictions(after: "今天", limit: 9).isEmpty)
        settings.learningEnabled = true
        #expect(learned() == ["攀岩"])
        settings.learningEnabled = false
        settings.clearLearning?()
        #expect(!FileManager.default.fileExists(atPath: continuationFile.path))
        #expect(!FileManager.default.fileExists(atPath: spellingFile.path))
        settings.learningEnabled = true
        #expect(learned().isEmpty)
    }

    @Test func topicConsentStartsWithFreshCommitsAndCanBeRevokedWhilePaused() throws {
        defer { cleanup() }
        let settings = runtime.preferences
        let file = directory.appending(path: "topic-profiles.json")
        func hasTopics() -> Bool { FileManager.default.fileExists(atPath: file.path) }
        func choose() {
            session.hide()
            confirm()
            type("panyan")
            session.send(.space)
            runtime.flushLearning()
        }
        settings.showPredictions = false
        settings.persistTopics = false
        choose()
        choose()
        #expect(!hasTopics())
        settings.persistTopics = true
        choose()
        #expect(!hasTopics())
        choose()
        let saved = try String(contentsOf: file, encoding: .utf8)
        #expect(!saved.contains("今天") && !saved.contains("攀岩"))
        settings.learningEnabled = false
        #expect(hasTopics())
        settings.persistTopics = false
        #expect(!hasTopics())
        #expect(FileManager.default.fileExists(atPath: continuationFile.path))
        settings.learningEnabled = true
        settings.persistTopics = true
        choose()
        choose()
        #expect(hasTopics())
        settings.clearLearning?()
        runtime.flushLearning()
        #expect(!hasTopics())
        #expect(!FileManager.default.fileExists(atPath: continuationFile.path))
    }

    @Test func adjacentNativeTextViewCommitsLearnButClearingDuringAnEditBreaksThePair() {
        defer { cleanup() }
        let view = TrialEditor(frame: NSRect(x: 0, y: 0, width: 560, height: 90))
        let live = InputSession(client: view, runtime: runtime)
        defer { live.hide() }
        runtime.preferences.learningEnabled = true
        type("jintian", into: live)
        live.send(.space)
        type("panyan", into: live)
        live.send(.space)
        #expect(view.string == "今天攀岩")
        #expect(learned() == ["攀岩"])
        live.hide()
        type("jintian", into: live)
        live.send(.space)
        type("panyan", into: live)
        runtime.preferences.clearLearning?()
        live.send(.space)
        #expect(view.string == "今天攀岩今天攀岩")
        #expect(learned().isEmpty)
    }

    @Test func immediateBackspaceWithdrawsLearningAtTheOriginalCaretOnly() throws {
        defer { cleanup() }
        runtime.preferences.learningEnabled = true
        confirm()
        type("tian")
        let second = try #require(session.composition.candidates.dropFirst().first)
        session.send(.character("2"))
        #expect(learned() == [second.text])
        #expect(runtime.engine.convert("tian").candidates.first?.text == second.text)
        #expect(!session.send(.backspace))
        #expect(learned().isEmpty)
        #expect(runtime.engine.convert("tian").candidates.first?.text == "天")
        confirm()
        type("panyan")
        session.send(.space)
        editor.selection = NSRange(location: 0, length: 0)
        #expect(!session.send(.backspace))
        #expect(learned() == ["攀岩"])
    }

    @Test func onlyConfirmedChoicesLearnIncludingNondefaultDigitsAndClicks() async throws {
        defer { cleanup() }
        runtime.preferences.learningEnabled = true
        confirm()
        type("tian")
        let second = try #require(session.composition.candidates.dropFirst().first)
        session.send(.character("2"))
        #expect(learned() == [second.text])
        runtime.preferences.clearLearning?()
        #expect(learned().isEmpty)
        try enableModel()
        _ = try await offer()
        #expect(try tab())
        #expect(session.send(.cancel))
        #expect(learned().isEmpty)
        for click in [false, true] {
            let words = try await offer()
            try #require(words.count >= 2)
            if click {
                #expect(session.send(.select(1)))
            } else {
                #expect(try tab())
                #expect(session.send(.character("2")))
            }
            #expect(learned() == [words[1]])
            runtime.preferences.clearLearning?()
            #expect(learned().isEmpty)
        }
    }

    @Test func canceledMovedOrRejectedCompositionsAndDifferentOwnersNeverLearn() {
        defer { cleanup() }
        runtime.preferences.learningEnabled = true
        confirm()
        type("panyan")
        session.send(.cancel)
        #expect(learned().isEmpty)
        confirm()
        type("panyan")
        editor.selection = NSRange(location: 0, length: 0)
        session.send(.space)
        #expect(learned().isEmpty)
        session.hide()
        confirm()
        type("panyan")
        editor.rejectInsert = true
        session.send(.space)
        #expect(learned().isEmpty)
        session.hide()
        confirm() // even a rejected first word must not become an anchor
        editor.rejectInsert = false
        type("panyan")
        session.send(.space)
        #expect(learned().isEmpty)
        session.hide()
        confirm()
        type("pan")
        let otherClient = PredictionClient()
        let other = InputSession(client: otherClient, runtime: runtime)
        defer { other.hide() }
        type("panyan", into: other)
        other.send(.space)
        type("yan")
        session.send(.space)
        #expect(learned().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: continuationFile.path))
    }

    @Test func secureInputAndSensitiveTermsBlockTheSequence() {
        defer { cleanup() }
        runtime.preferences.learningEnabled = true
        editor.secureInput = true
        confirm()
        type("panyan")
        session.send(.space)
        runtime.flushLearning()
        #expect(!FileManager.default.fileExists(atPath: spellingFile.path))
        #expect(learned().isEmpty)
        #expect(session.composition.context.isEmpty)
        editor.secureInput = false
        session.hide()
        confirm()
        type("mima")
        session.send(.space)
        type("panyan")
        session.send(.space)
        confirm()
        runtime.flushLearning()
        #expect(editor.inserted.hasSuffix("今天密码攀岩今天"))
        #expect(!FileManager.default.fileExists(atPath: continuationFile.path))
    }
}

extension PredictionSessionTests {
    @Test func diagnosticsCountSelectionsButSampleNondefaultChoicesOnlyWhenEnabled() async throws {
        defer { cleanup() }
        let settings = runtime.preferences
        #expect(settings.diagnosticsEnabled && runtime.diagnostics.captureChoices)
        settings.captureChoices = false
        settings.learningEnabled = false
        type("tian")
        session.send(.character("2"))
        session.hide()
        let initial = try await runtime.diagnostics.report()
        let samples = try await runtime.diagnostics.choices()
        #expect(initial.count(.selection) == 1)
        #expect(initial.selected(.full, context: false) == 1)
        #expect(samples.isEmpty)

        settings.captureChoices = true
        confirm()
        session.hide()
        type("tian")
        #expect(session.composition.selection == 0)
        session.send(.character("2"))
        #expect(editor.inserted == "田今天田")
        let report = try await runtime.diagnostics.report()
        let choices = try await runtime.diagnostics.choices()
        #expect(report.count(.selection) == 3)
        #expect(report.count(.confirmedByNumber) == 2)
        #expect(report.count(.confirmedBySpace) == 1)
        #expect(choices.count == 1)
        let sample = try #require(choices.first)
        #expect(sample.first == "天")
        #expect(sample.chosen == "田")
        #expect(sample.rank == 2)

        let clear = try #require(settings.clearChoices)
        try await clear()
        let remaining = try await runtime.diagnostics.choices()
        let retained = try await runtime.diagnostics.report()
        #expect(remaining.isEmpty)
        #expect(retained.count(.selection) == 3)
    }

    @Test func diagnosticsExcludeSecureCompositionsEvenWhenSecurityChangesMidSpelling() async throws {
        defer { cleanup() }
        runtime.preferences.captureChoices = true
        editor.secureInput = true
        type("tian")
        session.send(.character("2"))
        session.hide()
        editor.secureInput = false
        type("ti")
        editor.secureInput = true
        type("a")
        editor.secureInput = false
        type("n")
        session.send(.character("2"))
        #expect(editor.inserted == "田田")
        let report = try await runtime.diagnostics.report()
        let choices = try await runtime.diagnostics.choices()
        #expect(report.count(.selection) == 0)
        #expect(choices.isEmpty)
    }

    @Test func diagnosticsSeparateRawReturnAndSegmentsFromWholeCandidateSelection() async throws {
        defer { cleanup() }
        runtime.preferences.captureChoices = true
        type("jintian")
        session.send(.enter)
        #expect(editor.inserted == "jintian")
        type("jintian")
        session.send(.move(-1))
        session.send(.space)
        #expect(session.composition.raw == "tian")
        session.send(.character("2"))
        #expect(editor.inserted == "jintian今田")
        let report = try await runtime.diagnostics.report()
        let choices = try await runtime.diagnostics.choices()
        #expect(report.count(.rawReturn) == 1)
        #expect(report.count(.segment) == 1)
        #expect(report.count(.selection) == 0)
        #expect(choices.isEmpty)
    }

    @Test func rejectedInsertDoesNotBecomeAChoiceSample() async throws {
        defer { cleanup() }
        runtime.preferences.captureChoices = true
        editor.rejectInsert = true
        type("tian")
        session.send(.select(1))
        #expect(editor.inserted.isEmpty)
        let report = try await runtime.diagnostics.report()
        let choices = try await runtime.diagnostics.choices()
        #expect(report.count(.selection) == 1)
        #expect(report.count(.insertionUnverified) == 1)
        #expect(choices.isEmpty)
    }

    @Test func diagnosticsCanBeStoppedAndClearedWithoutReenablingCollection() async throws {
        defer { cleanup() }
        let settings = runtime.preferences
        settings.captureChoices = true
        type("tian")
        session.send(.select(1))
        session.hide()
        // Disabling drops unsaved events and deletes the separate word samples.
        let saved = try await runtime.diagnostics.report()
        #expect(saved.count(.selection) == 1)
        let savedChoices = try await runtime.diagnostics.choices()
        #expect(savedChoices.count == 1)
        settings.diagnosticsEnabled = false
        #expect(!settings.captureChoices)
        confirm()
        type("tian")
        session.send(.enter)
        let stopped = try await runtime.diagnostics.report()
        #expect(stopped.count(.selection) == 1)
        #expect(stopped.count(.rawReturn) == 0)
        let clear = try #require(settings.clearDiagnostics)
        try await clear()
        let cleared = try await runtime.diagnostics.report()
        let choices = try await runtime.diagnostics.choices()
        #expect(cleared.count(.selection) == 0)
        #expect(choices.isEmpty)
        #expect(!settings.diagnosticsEnabled)
        settings.diagnosticsEnabled = true
        settings.captureChoices = true
        let restored = try await runtime.diagnostics.choices()
        #expect(restored.isEmpty)
    }

    @Test func predictionAcceptanceIsNotCountedAsAnIndependentPredictionHit() async throws {
        defer { cleanup() }
        try enableModel()
        let words = try await offer()
        #expect(try tab())
        #expect(session.send(.space))
        session.hide()
        #expect(editor.inserted == "今天" + words[0])
        let report = try await runtime.diagnostics.report()
        #expect(report.count(.selection) == 1)
        #expect(report.count(.predictionShown) == 1)
        #expect(report.count(.predictionAccepted) == 1)
        #expect(report.count(.predictionCompared) == 0)
        #expect(report.count(.predictionHit1) == 0)
    }

    @Test func independentlyTypedContinuationIsComparedWithTheVisiblePredictionOnce() async throws {
        defer { cleanup() }
        try enableModel()
        let words = try await offer()
        #expect(words.first == "天气")
        type("tianqi")
        session.send(.space)
        session.hide()
        #expect(editor.inserted == "今天天气")
        let report = try await runtime.diagnostics.report()
        #expect(report.count(.selection) == 2)
        #expect(report.selected(.full, context: true) == 1)
        #expect(report.count(.predictionShown) == 1)
        #expect(report.count(.predictionAccepted) == 0)
        #expect(report.count(.predictionCompared) == 1)
        #expect(report.count(.predictionHit1) == 1)
        #expect(report.count(.predictionHit5) == 1)
        #expect(report.count(.predictionHitVisible) == 1)
    }
}

extension PredictionSessionTests {
    @Test func predictionsCannotBeComparedAcrossPanelsOrChangedInsertionPoints() async throws {
        defer { cleanup() }
        try enableModel()
        _ = try await offer()
        type("ti")
        let otherClient = PredictionClient()
        let other = InputSession(client: otherClient, runtime: runtime)
        defer { other.hide() }
        type("jin", into: other)
        type("anqi")
        session.send(.space)
        session.hide()
        _ = try await offer()
        type("tianqi")
        editor.markedSelection.location = 0
        session.send(.space)
        let report = try await runtime.diagnostics.report()
        #expect(report.count(.predictionReplaced) == 2)
        #expect(report.count(.predictionCompared) == 0)
    }

    @Test func privacyBoundariesSuppressSamplesWithoutEnablingLearning() async throws {
        defer { cleanup() }
        runtime.preferences.learningEnabled = false
        type("mima")
        session.send(.space)
        type("tian")
        session.send(.character("2"))
        #expect(try await runtime.diagnostics.choices().isEmpty)
        session.hide()
        type("ti")
        try await runtime.diagnostics.clear()
        type("an")
        session.send(.select(1))
        session.hide()
        type("tian")
        runtime.preferences.captureChoices = false
        runtime.preferences.captureChoices = true
        session.send(.select(1))
        #expect(try await runtime.diagnostics.choices().isEmpty)
        #expect(!runtime.preferences.learningEnabled)
    }

    @Test func choiceUsesAbsoluteRankAndRecordsConfirmationMethodAfterNavigation() async throws {
        defer { cleanup() }
        // Keep the same baseline order across repeated nondefault choices.
        runtime.preferences.learningEnabled = false
        type("tian")
        session.send(.move(1))
        session.send(.enter)
        session.hide()
        type("tian")
        session.send(.select(1))
        session.hide()
        type("tian")
        session.send(.move(1))
        session.composition.setRows(session.composition.candidates.indices.map { $0..<($0 + 1) })
        #expect(session.composition.pageStart == 1)
        session.send(.character("1"))
        #expect(editor.inserted == "田田田")
        let samples = try await runtime.diagnostics.choices()
        let report = try await runtime.diagnostics.report()
        #expect(report.count(.confirmedByReturn) == 1)
        #expect(report.count(.confirmedByClick) == 1)
        #expect(report.count(.rawReturn) == 0)
        #expect(samples.count == 1)
        #expect(samples.first?.rank == 2)
    }
}

extension PredictionSessionTests {
    @Test func initialsUseTheEnginesReadingAndExportContainsNoText() async throws {
        defer { cleanup() }
        runtime.preferences.captureChoices = true
        type("jt")
        session.send(.space)
        #expect(editor.inserted == "今天")
        type("tian")
        session.send(.character("2"))
        let report = try await runtime.diagnostics.report()
        #expect(report.selected(.initials2, context: false) == 1)
        #expect(report.selected(.full, context: true) == 1)
        #expect(report.firstInitials == "100.0%")
        let load = try #require(runtime.preferences.loadDiagnostics)
        let stats = try await load()
        let encoded = String(decoding: stats.json, as: UTF8.self)
        #expect(!encoded.contains("今天") && !encoded.contains("田") && !encoded.contains("tian"))
        #expect(stats.summary.contains("非首选最多"))
        #expect(stats.metrics.count == 3)
        let loadWords = try #require(runtime.preferences.loadChoices)
        #expect(try await loadWords().first?.contains("天 → 田") == true)
    }
}

extension PredictionSessionTests {
    @Test func fastTypingUsesOneForecastAndLearnsTheVisibleChoice() async throws {
        let clock = ManualPredictionScheduler(predictor)
        let target = InputSession(client: editor, runtime: runtime, predictionScheduler: clock)
        defer { target.hide(); predictor.stop(); cleanup() }
        predictor.scores = ["背景": -2.0]
        confirm(in: target)
        type("b", into: target)
        try await clock.finish()
        #expect(predictor.requests == ["今天"])
        #expect(predictor.fallback.isEmpty)
        type("eijing", into: target)
        #expect(target.composition.candidates.prefix(2).map(\.text) == ["背景", "北京"])
        #expect(predictor.requests.count == 1)
        target.send(.character("2"))
        #expect(editor.inserted == "今天北京")
        #expect(runtime.engine.convert("beijing").match == .preferred)
        #expect(runtime.engine.convert("beijing").candidates.first?.text == "北京")
    }

    @Test func slowTypingReusesTheForecastThatProducedThePassiveRow() async throws {
        let (target, clock) = try modelSession()
        defer { target.hide(); predictor.stop(); cleanup() }
        predictor.scores = ["背景": -2.0]
        confirm(in: target)
        confirm(in: target)
        try await clock.advance(by: 90)
        try await clock.advance(by: 65)
        try #require(runtime.panel.predictions(for: target) != nil)
        type("b", into: target)
        try await clock.finish()
        type("eijing", into: target)
        #expect(predictor.requests == ["今天今天"])
        #expect(target.composition.candidates.first?.text == "背景")
        target.send(.space)
        #expect(editor.inserted == "今天今天背景")
    }

    @Test func lateAnswerCannotChangeDisplayedSpellingOrItsSpaceKey() async throws {
        let clock = ManualPredictionScheduler(predictor)
        let target = InputSession(client: editor, runtime: runtime, predictionScheduler: clock)
        defer { target.hide(); predictor.stop(); cleanup() }
        predictor.scores = ["背景": -1.0]
        predictor.hold = true
        confirm(in: target)
        type("b", into: target)
        try await clock.advance(by: 0)
        try #require(predictor.isWaiting)
        type("eijing", into: target)
        let original = target.composition.candidates
        try #require(original.first?.text == "北京")
        predictor.release()
        try await clock.finish()
        #expect(target.composition.candidates == original)
        target.send(.space)
        #expect(editor.inserted == "今天北京")
    }

    @Test func typingDuringScoringOnlyChangesFutureKeys() async throws {
        let (target, clock) = try modelSession()
        defer { target.hide(); predictor.stop(); cleanup() }
        predictor.scores = ["背景": -1.0]
        predictor.hold = true
        confirm(in: target)
        confirm(in: target)
        try await clock.advance(by: 90)
        try #require(predictor.isWaiting)
        type("be", into: target)
        let original = target.composition.candidates
        predictor.release()
        try await clock.finish()
        #expect(target.composition.candidates == original)
        type("ijing", into: target)
        #expect(predictor.requests.count == 1 && target.composition.candidates.first?.text == "背景")
        #expect(runtime.panel.predictions(for: target) == nil)
        target.send(.enter)
        #expect(editor.inserted == "今天今天beijing")
    }

    @Test func turningOffTheModelOrMovingTheCaretDiscardsAllHints() async throws {
        let clock = ManualPredictionScheduler(predictor)
        let target = InputSession(client: editor, runtime: runtime, predictionScheduler: clock)
        defer { target.hide(); predictor.stop(); cleanup() }
        predictor.scores = ["背景": -2.0]
        confirm(in: target)
        editor.selection.location = 0
        type("beijing", into: target)
        try await clock.finish()
        #expect(predictor.requests.isEmpty)
        #expect(target.composition.candidates.first?.text == "北京")
        target.send(.cancel)
        editor.selection.location = editor.inserted.utf16.count
        confirm(in: target)
        type("b", into: target)
        try await clock.finish()
        #expect(predictor.requests.count == 1)
        runtime.preferences.localQwenEnabled = false
        type("eijing", into: target)
        #expect(target.composition.candidates.first?.text == "北京")
    }
}

extension PredictionSessionTests {
    @Test func menuLowersLearnedWordWithoutCommittingAndRestoresItAcrossRestart() throws {
        defer { cleanup() }
        try beginPersonalizedSpelling()
        let before = session.composition.candidates
        let caret = editor.selection
        let marked = editor.markedSelection
        let menu = try #require(runtime.panel.candidateMenu(at: CGPoint(x: 12, y: 14)))
        menu.performActionForItem(at: try #require(menu.items.firstIndex { $0.title == "降低优先级" }))
        let lowered = session.composition.candidates
        #expect(editor.inserted == "田" && editor.selection == caret && editor.markedSelection == marked)
        #expect(lowered.first?.text == "天")
        #expect(lowered.map(\.text).sorted() == before.map(\.text).sorted())
        #expect(runtime.engine.convert("tian").candidates.first?.text == "田")
        session.send(.toggleExpansion)
        session.send(.toggleExpansion)
        #expect(session.composition.candidates == lowered)
        session.send(.cancel)
        session.hide()
        runtime.flushLearning()
        let restarted = Runtime(lexicon: runtime.engine.lexicon, testMode: true, testDirectory: directory)
        let next = InputSession(client: editor, runtime: restarted)
        defer { next.hide(); restarted.flushLearning(); restarted.diagnostics.flush() }
        restarted.panel.alphaValue = 0.001
        type("tian", into: next)
        #expect(next.composition.candidates == lowered)
        let slot = try #require(lowered.firstIndex { $0.text == "田" })
        let restore = try #require(next.candidateMenu(at: slot, text: "田"))
        #expect(restore.isDemoted)
        restore.perform(.restore)
        #expect(next.composition.candidates == before)
        next.candidateMenu(at: 0, text: "田")?.perform(.demote)
        next.send(.character(Character(String(slot + 1))))
        #expect(editor.inserted == "田田")
    }

    @Test func confirmedDeletionRemovesAllSpellingsAndManualCopiesButPreservesOtherWords() throws {
        defer { cleanup() }
        let phrases = directory.appending(path: "phrases.json")
        let data = Data("""
            [{"code":"bei jing","text":"北京"},{"code":"bj","text":"北京"},
             {"code":"bei jing da xue","text":"北京大学"}]
            """.utf8)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: phrases)
        let app = Runtime(lexicon: runtime.engine.lexicon, testMode: true, testDirectory: directory)
        app.panel.alphaValue = 0.001
        let target = InputSession(client: editor, runtime: app)
        defer { target.hide(); app.flushLearning(); app.diagnostics.flush() }
        for code in ["beijing", "bj"] {
            _ = app.engine.learnConfirmed(input: code, text: "北京", after: "我们想去")
        }
        type("beijing", into: target)
        let menu = try #require(app.panel.candidateMenu(at: CGPoint(x: 15, y: 14)))
        let confirmation = try #require(menu.items.first { $0.title == "彻底删除此词" }?.submenu)
        #expect(app.preferences.phrases.count == 3)
        confirmation.performActionForItem(at: 0)
        #expect(editor.inserted.isEmpty && target.composition.raw == "beijing")
        #expect(target.composition.candidates.first?.text == "背景")
        #expect(app.preferences.phrases.map(\.text) == ["北京大学"])
        #expect(app.engine.convert("beijingdaxue").candidates.first?.text == "北京大学")
        for file in ["learned.json", "continuations.json", "personal-model.json"] {
            let json = try String(contentsOf: directory.appending(path: file), encoding: .utf8)
            #expect(!json.contains("北京"))
        }
        target.send(.space)
        #expect(editor.inserted == "背景")
        target.hide()
        app.flushLearning()
        let restarted = Runtime(lexicon: app.engine.lexicon, testMode: true, testDirectory: directory)
        defer { restarted.flushLearning(); restarted.diagnostics.flush() }
        #expect(restarted.preferences.phrases.map(\.text) == ["北京大学"])
        for code in ["beijing", "bj", "bei'jing"] {
            #expect(!restarted.engine.convert(code).candidates.contains { $0.text == "北京" })
        }
        #expect(!restarted.engine.predictions(after: "我们想去", limit: 9).contains("北京"))
        #expect(restarted.engine.learnConfirmed(input: "bj", text: "北京", after: "我们想去") == nil)
        #expect(restarted.engine.vetoesForecast("北京", input: "beijing", after: "我们想去"))
        restarted.preferences.clearLearning?()
        #expect(restarted.engine.candidatePreferences.isBlocked("北京"))
    }

    @Test func predictionMenuPreservesEveryVisibleWordAndDoesNotCommitOrDismissTheRow() async throws {
        defer { cleanup() }
        try enableModel()
        let original = try await offer()
        let word = try #require(original.first)
        let strip = try #require(runtime.panel.candidateMenu(at: CGPoint(x: CandidateLayout.predictionHintWidth + 8, y: 14)))
        strip.performActionForItem(at: try #require(strip.items.firstIndex { $0.title == "降低优先级" }))
        let row = try #require(runtime.panel.predictions(for: session))
        let now = row.cells.map(\.text)
        #expect(now.first != word && now.sorted() == original.sorted() && row.selection == nil)
        #expect(editor.inserted == "今天" && session.composition.context == "今天")
        let lowered = try #require(now.firstIndex(of: word))
        let menu = try #require(session.candidateMenu(at: lowered, text: word))
        #expect(menu.isDemoted)
        menu.perform(.restore)
        #expect(runtime.panel.predictions(for: session)?.cells.map(\.text) == original)
        session.candidateMenu(at: 0, text: word)?.perform(.demote)
        #expect(try tab())
        session.send(.character(Character(String(lowered + 1))))
        #expect(editor.inserted == "今天" + word)
        session.hide()
        let next = try await offer()
        let index = try #require(next.firstIndex(of: word))
        #expect(index > 0)
        session.candidateMenu(at: index, text: word)?.perform(.forget)
        #expect(runtime.panel.predictions(for: session)?.cells.contains { $0.text == word } == false)
        #expect(editor.inserted == "今天" + word + "今天")
        #expect(!runtime.engine.predictions(after: "今天", limit: 9).contains(word))
        #expect(try tab())
        session.send(.space)
        #expect(editor.inserted != "今天" + word + "今天" + word)
    }

    @Test func wordMenusRespectSecureMovedAndStaleClientsAndDoNotExposeSensitiveTerms() throws {
        defer { cleanup() }
        type("mima")
        #expect(session.candidateMenu(at: 0, text: "密码") == nil)
        session.send(.cancel)
        type("beijing")
        let menu = try #require(session.candidateMenu(at: 0, text: "北京"))
        let old = editor.selection
        editor.selection.location += 1
        menu.perform(.forget)
        editor.selection = old
        editor.secureInput = true
        menu.perform(.demote)
        #expect(session.candidateMenu(at: 0, text: "北京") == nil)
        editor.secureInput = false
        session.send(.cancel)
        type("beijing")
        menu.perform(.forget)
        #expect(!runtime.engine.candidatePreferences.hasBlockedWords)
        #expect(runtime.engine.candidatePreferences.demotions(input: "beijing", after: "") == nil)
        #expect(editor.inserted.isEmpty)
    }

    @Test func pausedLearningAllowsDeletingExistingRecordsWithoutReenablingIt() throws {
        defer { cleanup() }
        runtime.engine.scenario = .chat
        for _ in 0..<2 {
            _ = runtime.engine.learnConfirmed(input: "beijing", text: "北京", after: "我们准备去")
        }
        runtime.preferences.learningEnabled = false
        type("beijing")
        let menu = try #require(session.candidateMenu(at: 0, text: "北京"))
        menu.perform(.forget)
        #expect(!runtime.engine.learningEnabled && runtime.engine.continuationMemory == nil)
        #expect(session.composition.candidates.first?.text == "背景")
        for file in ["learned.json", "continuations.json", "personal-model.json", "personal-scenarios.json"] {
            let json = try String(contentsOf: directory.appending(path: file), encoding: .utf8)
            #expect(!json.contains("北京"))
        }
        runtime.preferences.learningEnabled = true
        #expect(!runtime.engine.convert("beijing").candidates.contains { $0.text == "北京" })
    }

    @Test func manualPriorityAppliesAfterModelPromotionAndBlockedWordsCannotReturn() async throws {
        let clock = ManualPredictionScheduler(predictor)
        let target = InputSession(client: editor, runtime: runtime, predictionScheduler: clock)
        defer { target.hide(); predictor.stop(); cleanup() }
        predictor.scores = ["背景": -2]
        func spell() async throws {
            confirm(in: target)
            type("b", into: target)
            try await clock.finish()
            type("eijing", into: target)
        }
        try await spell()
        try #require(target.composition.candidates.first?.text == "背景")
        target.candidateMenu(at: 0, text: "背景")?.perform(.demote)
        #expect(target.composition.candidates.prefix(2).map(\.text) == ["北京", "背景"])
        target.send(.cancel)
        try await spell()
        #expect(target.composition.candidates.prefix(2).map(\.text) == ["北京", "背景"])
        target.candidateMenu(at: 1, text: "背景")?.perform(.forget)
        target.send(.cancel)
        try await spell()
        #expect(!target.composition.candidates.contains { $0.text == "背景" })
        #expect(editor.inserted == "今天今天今天")
    }
}

extension PredictionSessionTests {
    @Test func invalidCaretDuringPredictionDeletionRetiresOldClicks() async throws {
        defer { cleanup() }
        try enableModel()
        let offered = try await offer()
        let word = try #require(offered.first)
        let menu = try #require(session.candidateMenu(at: 0, text: word))
        editor.caretRect = .zero
        menu.perform(.forget)
        #expect(runtime.panel.predictions(for: session) == nil)
        #expect(!session.send(.cycleTone))
        #expect(editor.inserted == "今天")
        #expect(runtime.engine.candidatePreferences.isBlocked(word))
    }

    @Test func disabledAutomationDoesNotExposeManualDemotionDuringSecureInput() throws {
        defer { cleanup() }
        runtime.preferences.learningEnabled = false
        runtime.preferences.diagnosticsEnabled = false
        runtime.preferences.localQwenEnabled = false
        type("tian")
        let menu = try #require(session.candidateMenu(at: 0, text: "天"))
        menu.perform(.demote)
        #expect(session.composition.candidates.first?.text == "田")
        session.send(.cancel)
        editor.secureInput = true
        type("tian")
        #expect(session.composition.candidates.first?.text == "天")
        #expect(session.candidateMenu(at: 0, text: "天") == nil)
    }
}
