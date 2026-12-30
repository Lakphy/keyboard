import AppKit
import KeyboardCore
import Testing
@testable import keyboard

private final class UpwardPanelEngine: ConversionEngine {
    let language = "zh-Hans"
    let isWordCompletion: Bool
    init(english: Bool = false) { isWordCompletion = english }

    func accepts(_ character: Character, after input: String) -> Bool { character == "s" }

    func convert(_ input: String) -> Conversion {
        let words = ["是", "时", "使", "市", "式", "视", "事", "室", "师", "试", "石", "十"]
        return Conversion(markedText: input, candidates: words.map { Candidate($0, consumed: input.count) })
    }
}

@MainActor struct CandidateUpwardTests {
    @Test func placementUsesActualHeightEvenOnANegativeCoordinateDisplay() throws {
        let visible = CGRect(x: -1440, y: -830, width: 1440, height: 820)
        for distance: CGFloat in [0, 33.5, 34, 34.5, 69.5, 70, 95, 187.5, 188, 188.5, 790] {
            let caret = CGRect(x: -206, y: visible.minY + distance, width: 1, height: 18)
            func position(width: CGFloat, height: CGFloat) -> CGRect {
                let frame = CandidatePosition.frame(size: CGSize(width: width, height: height),
                                                    caret: caret, visible: visible)
                #expect(visible.contains(frame))
                #expect(distance < height + 6 ? frame.minY >= caret.maxY : frame.maxY <= caret.minY)
                return frame
            }

            // English completions may expand to just two rows without tabs.
            _ = position(width: 397, height: 64)
            let grid = position(width: 397, height: 182)
            for width: CGFloat in [41, 98, 306, 397] {
                let strip = position(width: width, height: 28)
                if (34..<188).contains(distance) {
                    // The panel hands off between two surfaces. A single
                    // interpolated rectangle would obscure the marked text.
                    #expect(CandidateMotion(from: strip, to: grid, now: 0) == nil)
                    #expect(CandidateMotion(from: grid, to: strip, now: 0) == nil)
                    continue
                }
                #expect(distance < 34 ? strip.minY == grid.minY : strip.maxY == grid.maxY)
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

    @Test func arrowUsesActualEnglishRowCountWithoutChangingTheActiveDigitMap() throws {
        let session = Composition(engine: UpwardPanelEngine(english: true))
        try #require(session.handle(.character("s")) == .refresh)
        let small = CandidateLayout(session: session, available: 397, limit: 9, catalog: nil)
        #expect(small.more)
        #expect(session.visibleDigitCount == small.rows[0].cells.count)
        #expect(small.expansionHeight == 64)
        try #require(session.handle(.toggleExpansion) == .refresh)
        let grid = CandidateLayout(session: session, available: 397, limit: 9, catalog: nil)
        #expect(grid.size.height == small.expansionHeight)
        let visible = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let caret = CGRect(x: 450, y: 95, width: 1, height: 18)
        #expect(!CandidatePosition.above(height: small.expansionHeight, caret: caret, visible: visible))
        #expect(CandidatePosition.above(height: CandidateLayout.expandedHeight, caret: caret, visible: visible))
    }

    @Test func reversingAChangeOfSidesPreservesBothFramesAndOpacity() throws {
        let caret = CGRect(x: -83, y: -60, width: 1, height: 21)
        let strip = CGRect(x: -105, y: -94, width: 105, height: 28)
        let grid = CGRect(x: -397, y: -33, width: 397, height: 182)
        var change = try #require(CandidateSideChange(strip: strip, grid: grid, caret: caret,
                                                     opening: true, opacity: 1, previous: nil))
        let resize = try #require(change.resize(now: 0))
        var lastWeight: CGFloat = 0
        for i in 0...100 {
            change.upper = resize.frame(at: Double(i) / 100 * resize.duration)
            #expect(!change.upper.intersects(caret) && !change.lower.intersects(caret))
            #expect(change.upper.minY == grid.minY)
            #expect(change.upperWeight >= lastWeight && change.upperWeight <= 1)
            lastWeight = change.upperWeight
            let reverse = try #require(CandidateSideChange(strip: strip, grid: grid, caret: caret, opening: false,
                                                           opacity: 1, previous: change))
            #expect(reverse.upper == change.upper && reverse.lower == change.lower)
            #expect(reverse.upperWeight == change.upperWeight)
        }
        #expect(lastWeight == 1)
    }

    @MainActor private final class Fixture {
        let visible: CGRect
        let session = Composition(engine: UpwardPanelEngine())
        let panel: CandidatePanel
        let alpha: CGFloat
        var animates: Bool {
            panel.animationsEnabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }

        init(animated: Bool = true) throws {
            _ = NSApplication.shared
            visible = try #require(NSScreen.main).visibleFrame.insetBy(dx: 5, dy: 5)
            panel = CandidatePanel()
            panel.alphaValue = 0.001
            panel.ignoresMouseEvents = true
            panel.animationsEnabled = animated
            alpha = panel.alphaValue
        }

        func caret(_ distance: CGFloat) -> CGRect {
            CGRect(x: (visible.maxX - 55).rounded(), y: (visible.minY + distance).rounded(),
                   width: 1, height: 18)
        }

        func send(_ key: InputKey, at caret: CGRect, change: StripUpdate = .interaction) throws {
            try #require(session.handle(key) == .refresh)
            panel.show(for: session, session: session, at: caret, clientLevel: 0,
                       limit: 9, catalog: nil, change: change) { _ in }
        }

        func checkSettled() {
            #expect(!panel.isResizing)
            #expect(panel.transitionFrame == nil)
            #expect(panel.alphaValue == alpha)
        }
    }

    @Test(arguments: [true, false])
    func opensAndClosesOnTheBestSideWithoutCoveringTheCaret(animationsEnabled: Bool) async throws {
        for distance: CGFloat in [17, 95, 245] {
            let fixture = try Fixture(animated: animationsEnabled)
            let panel = fixture.panel
            defer { panel.dismiss(for: fixture.session) }
            let caret = fixture.caret(distance)
            let stripAbove = distance < 34
            let gridAbove = distance < 188
            let crosses = stripAbove != gridAbove
            try fixture.send(.character("s"), at: caret, change: .spelling)
            let strip = panel.frame
            #expect(fixture.session.candidates.count > fixture.session.pageSize)
            #expect(panel.isVisible && strip.height == 28)
            #expect(stripAbove ? strip.minY == caret.maxY + 6 : strip.maxY == caret.minY - 6)
            #expect(panel.expandsUp == gridAbove)
            fixture.checkSettled()

            for opening in [true, false] {
                try fixture.send(.toggleExpansion, at: caret)
                #expect(panel.isResizing == fixture.animates)
                #expect((panel.transitionFrame != nil) == (crosses && fixture.animates))
                if fixture.animates && (opening || !crosses) {
                    // The first frame is applied synchronously, before a display tick.
                    #expect(panel.frame.height > 28 && panel.frame.height < 182)
                }
                let deadline = ContinuousClock.now + .seconds(3)
                while panel.isResizing && ContinuousClock.now < deadline {
                    let current = panel.frame
                    #expect(fixture.visible.contains(current))
                    #expect((28...182).contains(current.height))
                    if crosses {
                        if opening {
                            #expect(current.minY >= caret.maxY)
                        } else {
                            #expect(current.height == 28)
                            #expect((strip.maxY...strip.maxY + 4).contains(current.maxY))
                        }
                        if let outgoing = panel.transitionFrame {
                            #expect(fixture.visible.contains(outgoing))
                            #expect(opening ? outgoing.maxY <= caret.minY : outgoing.minY >= caret.maxY)
                        }
                    } else {
                        #expect(gridAbove ? current.minY == strip.minY : current.maxY == strip.maxY)
                    }
                    try await Task.sleep(for: .milliseconds(8))
                }
                fixture.checkSettled()
                if opening {
                    #expect(panel.frame.height == 182)
                    #expect(gridAbove ? panel.frame.minY == caret.maxY + 6 : panel.frame.maxY == caret.minY - 6)
                } else {
                    #expect(panel.frame == strip)
                    #expect(panel.expandsUp == gridAbove)
                }
            }
        }
    }

    @Test func immediateReversalsAndTypingDoNotRestartOrLeakTheHandoff() throws {
        let fixture = try Fixture()
        let panel = fixture.panel
        let caret = fixture.caret(95)
        defer { panel.dismiss(for: fixture.session) }
        try fixture.send(.character("s"), at: caret)
        for opening in [true, false, true] {
            try fixture.send(.toggleExpansion, at: caret)
            #expect(opening ? panel.frame.minY >= caret.maxY : panel.frame.maxY <= caret.minY)
        }
        #expect(panel.isResizing == fixture.animates)
        let beforeEditing = panel.frame
        try fixture.send(.character("s"), at: caret, change: .continuation)
        #expect(panel.isResizing == fixture.animates)
        #expect(panel.frame == beforeEditing)
        #expect(panel.transitionFrame == nil)
        #expect(panel.alphaValue == fixture.alpha)
        panel.dismiss(for: fixture.session)
        #expect(!panel.isVisible)
        fixture.checkSettled()
    }

    @Test func movingTheInsertionPointWhileTogglingSkipsTheHandoff() throws {
        let fixture = try Fixture()
        let panel = fixture.panel
        defer { panel.dismiss(for: fixture.session) }
        let old = fixture.caret(95)
        let moved = fixture.caret(145)
        try fixture.send(.character("s"), at: old)
        try fixture.send(.toggleExpansion, at: moved)
        fixture.checkSettled()
        #expect(panel.frame.minY == moved.maxY + 6)
        try fixture.send(.toggleExpansion, at: old)
        fixture.checkSettled()
        #expect(panel.frame.maxY == old.minY - 6)
    }

    @Test func predictionsStayBelowWheneverOneRowFits() throws {
        let fixture = try Fixture()
        let panel = fixture.panel
        defer { panel.dismiss(for: fixture.session) }
        for distance: CGFloat in [95, 34, 33] {
            let caret = fixture.caret(distance)
            panel.showPredictions(for: fixture.session, words: ["天气", "很好"], at: caret, clientLevel: 0,
                                  limit: 9) { _ in }
            #expect(panel.predictions(for: fixture.session) != nil)
            #expect(panel.frame.height == 28)
            #expect(distance < 34 ? panel.frame.minY == caret.maxY + 6 : panel.frame.maxY == caret.minY - 6)
            fixture.checkSettled()
        }
    }
}
