import AppKit
import KeyboardCore
import Testing
@testable import keyboard

private final class MenuEngine: ConversionEngine {
    let language = "zh-Hans"
    func accepts(_ character: Character, after input: String) -> Bool { true }
    func convert(_ input: String) -> Conversion {
        let words = Array(repeating: ["甲", "乙丙丁", "戊", "己", "庚"], count: 7)
        return Conversion(markedText: input, candidates: words.joined().map { Candidate($0, consumed: input.count) })
    }
}

@MainActor private final class MenuOwner: CandidateMenuSource {
    var requests: [String] = []
    var operations: [CandidateOperation] = []
    var onRequest: (() -> Void)?
    var offersMenu = true

    func candidateMenu(at index: Int, text: String) -> CandidateMenu? {
        requests.append("\(index) \(text)")
        onRequest?()
        guard offersMenu else { return nil }
        return CandidateMenu(isDemoted: index == 1) { [weak self] in self?.operations.append($0) }
    }
}

@MainActor struct CandidateMenuTests {
    @Test func localRightClickHandlesWindowlessEventsWithoutActivatingThePanel() async throws {
        let app = NSApplication.shared
        let visible = try #require(NSScreen.main).visibleFrame
        let caret = CGRect(x: visible.minX + 40, y: visible.maxY - 90, width: 1, height: 20)
        let panel = CandidatePanel()
        // WindowServer skips nearly transparent windows during hit testing.
        // Use a real hit surface for the event without a window number.
        panel.backgroundColor = .windowBackgroundColor
        panel.alphaValue = 0.15
        panel.animationsEnabled = false
        let owner = MenuOwner()
        // Exercise the application's own dispatch path, stopping just before
        // modal menu tracking. Never post events to the system or move the mouse.
        owner.offersMenu = false
        let active = app.isActive
        let keyWindow = app.keyWindow
        panel.showPredictions(for: owner, words: ["天气", "出门"], at: caret, clientLevel: 0, limit: 9) { _ in
            Issue.record("A right-click must not insert text")
        }
        defer { panel.dismiss(for: owner) }
        func click(_ location: CGPoint, window: Int) throws {
            let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1))
            app.sendEvent(event)
        }
        let local = CGPoint(x: CandidateLayout.predictionHintWidth + 18, y: 14)
        let screen = panel.convertPoint(toScreen: local)
        try click(local, window: panel.windowNumber)
        #expect(owner.requests == ["0 天气"])
        let deadline = ContinuousClock.now + .seconds(1)
        while NSWindow.windowNumber(at: screen, belowWindowWithWindowNumber: 0) != panel.windowNumber,
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(NSWindow.windowNumber(at: screen, belowWindowWithWindowNumber: 0) == panel.windowNumber)
        try click(screen, window: 0)
        #expect(owner.requests == ["0 天气", "0 天气"])
        panel.ignoresMouseEvents = true
        try click(screen, window: 0)
        #expect(owner.requests.count == 2)
        #expect(app.isActive == active && app.keyWindow === keyWindow && !panel.isKeyWindow)
    }

    @Test func hitTestingExcludesControlsAndResolvesScrolledVariableWidthCells() throws {
        let session = Composition(engine: MenuEngine())
        _ = session.handle(.character("k"))
        let strip = CandidateLayout(session: session, available: 397, limit: 5, catalog: nil)
        #expect(strip.menuCell(at: CGPoint(x: 0, y: 0), first: 0)?.id == 0)
        #expect(strip.menuCell(at: CGPoint(x: strip.rows[0].cells[0].width, y: 12), first: 0)?.id == 1)
        #expect(strip.menuCell(at: CGPoint(x: strip.size.width - 12, y: 12), first: 0) == nil)
        _ = session.handle(.toggleExpansion)
        let grid = CandidateLayout(session: session, available: 397, limit: 5, catalog: nil)
        try #require(grid.rows.count > 6)
        let first = 1
        for row in first..<(first + 5) {
            let y = grid.rowInset + CGFloat(row - first) * CandidateLayout.height
            var x = grid.rowInset
            for cell in grid.rows[row].cells {
                for edge in [x, x + cell.width - 0.5] {
                    #expect(grid.menuCell(at: CGPoint(x: edge, y: y), first: first)?.id == cell.id)
                }
                x += cell.width
            }
            #expect(grid.menuCell(at: CGPoint(x: x, y: y), first: first) == nil)
        }
        #expect(grid.menuCell(at: CGPoint(x: 3, y: 28), first: first) == nil)
        #expect(grid.menuCell(at: CGPoint(x: 28, y: 3), first: first) == nil)
        #expect(grid.menuCell(at: CGPoint(x: 28, y: grid.rowInset + CandidateLayout.gridHeight), first: first) == nil)
    }

    @Test func lazyPredictionMenuKeepsConfirmationSeparateAndRetiresWithItsRow() throws {
        _ = NSApplication.shared
        let visible = try #require(NSScreen.main).visibleFrame
        let caret = CGRect(x: visible.midX, y: visible.midY, width: 1, height: 20)
        let panel = CandidatePanel()
        panel.alphaValue = 0.001
        panel.animationsEnabled = false
        let owner = MenuOwner()
        defer { panel.dismiss(for: owner) }
        func show() {
            panel.showPredictions(for: owner, words: ["天气", "出门"], at: caret, clientLevel: 0, limit: 9) { _ in
                Issue.record("A word action should never commit a candidate")
            }
        }
        show()
        let first = CGPoint(x: CandidateLayout.predictionHintWidth, y: 14)
        let second = CGPoint(x: first.x + CandidateLayout.naturalWidth("天气"), y: 14)
        #expect(panel.candidateMenu(at: CGPoint(x: first.x - 1, y: 14)) == nil)
        #expect(owner.requests.isEmpty)
        let menu = try #require(panel.candidateMenu(at: first))
        #expect(owner.requests == ["0 天气"])
        menu.performActionForItem(at: try #require(menu.items.firstIndex { $0.title == "降低优先级" }))
        #expect(owner.operations == [.demote])
        let restore = try #require(panel.candidateMenu(at: second))
        #expect(owner.requests.last == "1 出门")
        restore.performActionForItem(at: try #require(restore.items.firstIndex { $0.title == "恢复优先级" }))
        let deletion = try #require(restore.items.first { $0.title == "彻底删除此词" })
        let confirmation = try #require(deletion.submenu)
        #expect(confirmation.items.first?.title == "确认删除「出门」")
        #expect(confirmation.items.first?.subtitle?.contains("以后不再推荐") == true)
        #expect(owner.operations == [.demote, .restore])
        confirmation.performActionForItem(at: 0)
        #expect(owner.operations == [.demote, .restore, .forget])
        show()
        confirmation.performActionForItem(at: 0)
        #expect(owner.operations.count == 3)
        owner.onRequest = { [weak panel, weak owner] in
            if let owner { panel?.dismiss(for: owner) }
        }
        #expect(panel.candidateMenu(at: first) == nil)
    }

    @Test func pendingScrollAndOwnerChangeInvalidateTheOldMenu() throws {
        _ = NSApplication.shared
        let visible = try #require(NSScreen.main).visibleFrame
        let caret = CGRect(x: visible.midX, y: visible.midY, width: 1, height: 20)
        let panel = CandidatePanel()
        panel.alphaValue = 0.001
        panel.animationsEnabled = false
        let owner = MenuOwner(), other = MenuOwner()
        defer { panel.dismiss(for: owner); panel.dismiss(for: other) }
        let session = Composition(engine: MenuEngine())
        _ = session.handle(.character("k"))
        _ = session.handle(.toggleExpansion)
        func show(_ source: MenuOwner, deferred: Bool = false) {
            panel.show(for: source, session: session, at: caret, clientLevel: 0,
                       limit: 5, catalog: nil, deferPresentation: deferred) { _ in }
        }
        show(owner)
        let top = CGPoint(x: 20, y: panel.frame.height - 16)
        let original = try #require(panel.candidateMenu(at: top))
        #expect(owner.requests == ["0 甲"])
        _ = session.handle(.highlight(25))
        show(owner, deferred: true)
        #expect(panel.candidateMenu(at: top) == nil)
        show(owner)
        original.performActionForItem(at: 1)
        #expect(owner.operations.isEmpty)
        let current = try #require(panel.candidateMenu(at: top))
        #expect(owner.requests.last == "5 甲")
        show(other)
        current.performActionForItem(at: 1)
        #expect(owner.operations.isEmpty && other.operations.isEmpty)
    }
}
