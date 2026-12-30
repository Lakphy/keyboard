import AppKit
import KeyboardCore
import KeyboardPinyin
import Testing
@testable import keyboard

struct CandidateMotionTests {
    @Test func typingStaysQuietAtVaryingSpeedsUntilAPause() {
        var cadence = TypingCadence()
        let samples = [101, 101.028, 101.096, 101.220, 101.38, 101.7, 102.2, 103].map { cadence.record(at: $0) }
        #expect(samples == [.spelling, .continuation, .continuation, .continuation,
                            .continuation, .continuation, .continuation, .spelling])
    }

    @Test func continuingAfterCommitDoesNotDependOnPanelLifetime() {
        var cadence = TypingCadence()
        _ = cadence.record(at: 0)
        let confirmation = cadence.record(at: 0.14)
        #expect(confirmation.exit(for: .commit, inlineEdit: true) == .finishTyping)
        #expect(confirmation.exit(for: .cancel, inlineEdit: true) == .finishTyping)
        #expect(StripExit.finishTyping.duration == 0)
        #expect(cadence.record(at: 0.38) == .continuation)
        var otherClient = TypingCadence()
        #expect(otherClient.record(at: 0.39) == .spelling)
        #expect(cadence.record(at: 1.2) == .spelling)
    }

    @Test func deliberateSelectionAndEscapeRetainTheirFeedback() {
        #expect(StripUpdate.continuation.exit(for: .commit, inlineEdit: false) == .commit)
        #expect(StripUpdate.continuation.exit(for: .cancel, inlineEdit: false) == .cancel)
        #expect(StripUpdate.spelling.exit(for: .commit, inlineEdit: true) == .commit)
    }

    @Test func staysOnTheCaretEdgeAndSettlesExactly() throws {
        for above in [true, false] {
            for opening in [true, false] {
                func bounds(_ height: CGFloat) -> CGRect {
                    CGRect(x: -1600, y: above ? 400 : 400 - height, width: 397, height: height)
                }
                let start = bounds(opening ? 28 : 182)
                let end = bounds(opening ? 182 : 28)
                let motion = try #require(CandidateMotion(from: start, to: end, now: 10))
                #expect(motion.frame(at: 9) == start)
                #expect(motion.frame(at: 11) == end)
                var last = start
                for i in 0...100 {
                    let frame = motion.frame(at: 10 + Double(i) / 100 * motion.duration)
                    #expect(frame == bounds(frame.height))
                    #expect((28...182).contains(frame.height))
                    #expect(opening ? frame.height >= last.height : frame.height <= last.height)
                    last = frame
                }
            }
        }
    }

    @Test func reversesAtThePresentationFrameAndNeverSweepsAcrossTheCaret() throws {
        let strip = CGRect(x: 150, y: 200, width: 397, height: 28)
        let grid = CGRect(x: 150, y: 46, width: 397, height: 182)
        let opening = try #require(CandidateMotion(from: strip, to: grid, now: 0))
        let middle = opening.frame(at: 0.08)
        #expect(middle.height > strip.height && middle.height < grid.height)
        let closing = try #require(CandidateMotion(from: middle, to: strip, now: 0.08))
        #expect(closing.frame(at: 0.08) == middle)
        #expect(closing.duration < opening.duration)
        #expect(closing.frame(at: 0.4) == strip)
        #expect(CandidateMotion(from: strip, to: grid.offsetBy(dx: 0, dy: 320), now: 0) == nil)
        #expect(CandidateMotion(from: strip, to: grid.offsetBy(dx: 900, dy: 0), now: 0) == nil)
        #expect(CandidateMotion(from: strip, to: strip, now: 0) == nil)
    }

    @Test func lateFirstDisplayTickStillEasesIn() throws {
        let strip = CGRect(x: 0, y: 100, width: 397, height: 28)
        let grid = CGRect(x: 0, y: 100, width: 397, height: 182)
        var opening = try #require(CandidateMotion(from: strip, to: grid, now: 1))
        #expect((29...38).contains(opening.initialFrame.height))
        let first = opening.advance(to: 1.078)
        #expect((opening.initialFrame.height...55).contains(first.height))
        #expect(opening.advance(to: 1.15).height > first.height)
        #expect(opening.advance(to: 1.35) == grid)
    }

    @MainActor @Test func insertCallbackCanReplaceTheRetiredPanel() throws {
        _ = NSApplication.shared
        let panel = CandidatePanel()
        panel.alphaValue = 0.001
        panel.ignoresMouseEvents = true
        let a = NSObject(), b = NSObject()
        defer { panel.dismiss(for: b) }
        let origin = try #require(NSScreen.main?.visibleFrame.origin)
        let rect = CGRect(x: origin.x + 100, y: origin.y + 150, width: 2, height: 20)
        panel.showPredictions(for: a, words: ["今天"], at: rect, clientLevel: 0, limit: 9) { _ in }
        #expect(panel.predictions(for: a) != nil)
        var deliveries = 0
        panel.dismiss(for: a) { token in
            deliveries += 1
            #expect(panel.revision == token && panel.predictions(for: a) == nil)
            panel.showPredictions(for: b, words: ["明天"], at: rect, clientLevel: 0, limit: 9) { _ in }
        }
        panel.dismiss(for: a) { _ in deliveries += 1 }
        #expect(deliveries == 2)
        #expect(panel.predictions(for: b)?.cells.first?.text == "明天")
    }

    @MainActor @Test func exitCannotHideTheNextWordOrStealItsInput() async throws {
        _ = NSApplication.shared
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Lexicon.build(tsv: "ni\t你\t450\nhao\t好\t220\nni hao\t你好\t500", to: file)
        let runtime = try Runtime(lexicon: Lexicon(url: file), testMode: true)
        let panel = runtime.panel
        panel.alphaValue = 0.001
        panel.animationsEnabled = true
        let editor = TrialEditor(frame: NSRect(x: 0, y: 0, width: 600, height: 120))
        let session = InputSession(client: editor, runtime: runtime, deferPresentation: true)
        defer { session.hide() }
        for c in "nihao" { _ = session.send(.character(c)) }
        try await Task.sleep(for: .milliseconds(60))
        #expect(panel.isVisible)
        #expect(session.send(.space))
        #expect(editor.string == "你好")
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            #expect(panel.isDismissing && panel.ignoresMouseEvents)
        }
        #expect(session.send(.character("n")))
        #expect(!panel.isDismissing && !panel.ignoresMouseEvents)
        try await Task.sleep(for: .milliseconds(185))
        #expect(panel.isVisible && editor.string == "你好n")
        #expect(session.send(.cancel))
        #expect(editor.string == "你好")
        session.hide()
        #expect(!panel.isVisible && !panel.isDismissing && !panel.ignoresMouseEvents)
        #expect(session.send(.character("n")))
        try await Task.sleep(for: .milliseconds(35))
        session.commitRaw()
        #expect(!panel.isVisible && !panel.isDismissing && editor.string == "你好n")
    }

    @MainActor @Test func typingFinishesOnTheNextTurnWithoutWaitingForAnExitAnimation() async throws {
        _ = NSApplication.shared
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Lexicon.build(tsv: "ni\t你\t450\n", to: file)
        let runtime = try Runtime(lexicon: Lexicon(url: file), testMode: true)
        let panel = runtime.panel
        panel.alphaValue = 0.001
        panel.animationsEnabled = true
        let editor = TrialEditor(frame: NSRect(x: 0, y: 0, width: 600, height: 120))
        let session = InputSession(client: editor, runtime: runtime)
        defer { session.hide() }
        for finish in [InputKey.space, .backspace, .character(",")] {
            editor.string = ""
            #expect(session.send(.character("n")))
            if finish != .backspace { #expect(session.send(.character("i"))) }
            #expect(panel.isVisible)
            #expect(session.send(finish))
            #expect(!session.composition.isActive)
            #expect(finish == .backspace ? editor.string.isEmpty : editor.string.hasPrefix("你"))
            await withCheckedContinuation { done in
                DispatchQueue.main.async { done.resume() }
            }
            #expect(!panel.isVisible && !panel.isDismissing)
        }
    }

    @MainActor @Test func pointerAndDigitPickTheSameItemAndRestoreMousePolicy() async throws {
        _ = NSApplication.shared
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Lexicon.build(tsv: "ni\t你\t450\nhao\t好\t220\nni hao\t你好\t500", to: file)
        let runtime = try Runtime(lexicon: Lexicon(url: file), testMode: true)
        let panel = runtime.panel
        panel.alphaValue = 0.001
        panel.ignoresMouseEvents = true
        panel.animationsEnabled = true
        let editor = TrialEditor(frame: NSRect(x: 0, y: 0, width: 600, height: 120))
        let session = InputSession(client: editor, runtime: runtime)
        defer { session.hide() }
        for key in [InputKey.select(1), .character("2")] {
            for c in "nihao" { _ = session.send(.character(c)) }
            #expect(session.composition.selection == 0)
            #expect(session.send(key))
            #expect(editor.string == "👋")
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                #expect(panel.isDismissing)
            }
            // The animation starts on the next main queue turn. Other tests
            // also create and lay out AppKit windows on this same actor.
            for _ in 0..<50 {
                if !panel.isDismissing { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(!panel.isDismissing)
            #expect(!panel.isVisible)
            #expect(panel.ignoresMouseEvents)
            editor.string = ""
        }
    }

    @MainActor @Test func cancelAndCommitInterruptTheActualPanel() async throws {
        _ = NSApplication.shared
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Lexicon.build(tsv: "ni\t你\t450\nhao\t好\t220\nni hao\t你好\t500", to: file)
        let runtime = try Runtime(lexicon: Lexicon(url: file), testMode: true)
        let panel = runtime.panel
        panel.alphaValue = 0.001
        panel.ignoresMouseEvents = true
        let editor = TrialEditor(frame: NSRect(x: 0, y: 0, width: 600, height: 120))
        let session = InputSession(client: editor, runtime: runtime)
        func type() { for c in "nihao" { _ = session.send(.character(c)) } }
        type()
        #expect(session.send(.toggleExpansion))
        #expect(!panel.isResizing && panel.frame.height == 182)
        #expect(session.send(.toggleExpansion))
        panel.animationsEnabled = true
        #expect(session.send(.toggleExpansion))
        #expect(session.send(.character("2")))
        #expect(editor.string == "👋")
        #expect(!panel.isVisible && !panel.isResizing)
        editor.string = ""
        type()
        #expect(session.send(.toggleExpansion))
        try await Task.sleep(for: .milliseconds(85))
        #expect(session.send(.toggleExpansion))
        #expect(session.send(.toggleExpansion))
        #expect(session.send(.cancel))
        try await Task.sleep(for: .milliseconds(330))
        #expect(!panel.isVisible && !panel.isResizing)
        #expect(editor.string.isEmpty)
    }
}
