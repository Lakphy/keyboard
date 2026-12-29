import AppKit
import KeyboardCore
import Testing
@testable import keyboard

private final class UpwardPanelEngine: ConversionEngine {
    let language = "zh-Hans"

    func accepts(_ character: Character, after input: String) -> Bool { character == "s" }

    func convert(_ input: String) -> Conversion {
        let words = ["是", "时", "使", "市", "式", "视", "事", "室", "师", "试", "石", "十"]
        return Conversion(markedText: input, candidates: words.map { Candidate($0, consumed: input.count) })
    }
}

@MainActor struct CandidateUpwardTests {
    @Test func theStripAndGridChooseTheSameSideEvenInTheBottomRightCorner() throws {
        let visible = CGRect(x: -1440, y: -830, width: 1440, height: 820)
        for distance: CGFloat in [0, 33, 34, 95, 187, 187.5, 188, 189, 790] {
            let caret = CGRect(x: -206, y: visible.minY + distance, width: 1, height: 18)
            for width: CGFloat in [41, 98, 306, 397] {
                let strip = CandidatePosition.frame(size: CGSize(width: width, height: 28),
                                                    caret: caret, visible: visible)
                let grid = CandidatePosition.frame(size: CGSize(width: 397, height: 182),
                                                   caret: caret, visible: visible)
                let above = distance < 188
                #expect(above ? strip.minY >= caret.maxY : strip.maxY <= caret.minY)
                #expect(above ? strip.minY == grid.minY : strip.maxY == grid.maxY)
                let opening = try #require(CandidateMotion(from: strip, to: grid, now: 0))
                let middle = opening.frame(at: opening.duration * 0.45)
                #expect(visible.contains(middle))
                #expect(grid.contains(middle) && middle.contains(strip))
                #expect(!middle.intersects(caret))
                let closing = try #require(CandidateMotion(from: middle, to: strip, now: 1))
                #expect(closing.frame(at: 1) == middle)
                #expect(closing.frame(at: 2) == strip)
            }
        }
    }

    @Test(arguments: [true, false])
    func expandingNearTheBottomKeepsTheCaretSidePinned(animationsEnabled: Bool) async throws {
        _ = NSApplication.shared
        let visible = try #require(NSScreen.main).visibleFrame
        let caret = NSRect(x: visible.midX.rounded(), y: (visible.minY + 95).rounded(),
                           width: 1, height: 18)
        let session = Composition(engine: UpwardPanelEngine())
        let panel = CandidatePanel()
        panel.alphaValue = 0.001
        panel.ignoresMouseEvents = true
        panel.animationsEnabled = animationsEnabled
        defer { panel.dismiss(for: session) }

        func show(_ change: StripUpdate = .interaction) {
            panel.show(for: session, session: session, at: caret, clientLevel: 0,
                       limit: 9, catalog: nil, change: change) { _ in }
        }

        try #require(session.handle(.character("s")) == .refresh)
        show()
        let strip = panel.frame
        // The strip could fit below, but the full grid could not. Reserving
        // room now prevents a jump across the insertion point on expansion.
        #expect(session.candidates.count > session.pageSize)
        #expect(panel.isVisible && !panel.isResizing)
        #expect(strip.height == 28)
        #expect(strip.minY == caret.maxY + 6)

        let animates = animationsEnabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for target: CGFloat in [182, 28] {
            try #require(session.handle(.toggleExpansion) == .refresh)
            show()
            #expect(panel.isResizing == animates)
            #expect(panel.frame.minY == strip.minY)
            if animates {
                // The initial frame is installed synchronously, before the
                // display link fires. No assumption about the refresh rate.
                #expect(panel.frame.height > 28 && panel.frame.height < 182)
            }
            let deadline = ContinuousClock.now + .seconds(3)
            while panel.isResizing && ContinuousClock.now < deadline {
                #expect(panel.frame.minY == strip.minY)
                #expect((28...182).contains(panel.frame.height))
                try await Task.sleep(for: .milliseconds(8))
            }
            try #require(!panel.isResizing)
            #expect(panel.frame.minY == strip.minY)
            #expect(panel.frame.height == target)
        }
        #expect(panel.frame == strip)

        // Reverse twice before the next display tick, then dismiss. Neither
        // the outgoing grid nor its display link may survive the session.
        for _ in 0..<3 {
            try #require(session.handle(.toggleExpansion) == .refresh)
            show()
            #expect(panel.frame.minY == strip.minY)
        }
        #expect(panel.isResizing == animates)
        let beforeEditing = panel.frame
        try #require(session.handle(.character("s")) == .refresh)
        show(.continuation)
        #expect(panel.isResizing == animates)
        #expect(panel.frame == beforeEditing)
        panel.dismiss(for: session)
        #expect(!panel.isVisible && !panel.isResizing)
    }
}
