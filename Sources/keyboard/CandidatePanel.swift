import AppKit
import SwiftUI
import QuartzCore
import KeyboardCore
import KeyboardPinyin

private struct ClosingGrid {
    let layout: CandidateLayout
    let first: Int
}

// A snapshot owns the rendered cells through the next SwiftUI transaction.
// An old button can never index into a later composition.
private struct CandidateStrip: View {
    let layout: CandidateLayout
    var selection: Int
    var row: Int
    let first: Int
    let action: (InputKey) -> Void
    let enabled: Bool
    let change: StripUpdate
    let enter: Bool
    let lifetime: UInt64
    let anchor: UnitPoint
    let expandsUp: Bool
    var exit: StripExit = .immediate
    let previousFocus: CGRect?
    let animatesSpacing: Bool
    let outgoing: ClosingGrid?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: Int?
    @State private var hoveringChevron = false
    private var moving: Bool { enabled && !reduceMotion }
    private var navigating: Bool { moving && change == .interaction }
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var scale
    private var pixel: CGFloat { 1 / max(1, scale) }
    private var rule: Color { .primary.opacity(contrast == .increased ? 0.32 : 0.077) }
    var body: some View {
        // A flexible glass surface follows the window's current bounds.
        // Text remains at full size and fixed row heights throughout.
        Color.clear
            .overlay(alignment: .topLeading) {
                content
                    .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
                    .overlay(alignment: .topLeading) {
                        if let outgoing {
                            let previous = outgoing.layout
                            VStack(spacing: 0) {
                                // Freeze grid labels and dividers in their original slots
                                // until the shrinking glass edge covers them.
                                VStack(spacing: 0) {
                                    ForEach(previous.rows.dropFirst(outgoing.first + 1).prefix(4)) { line in
                                        candidateRow(line, layout: previous, firstVisible: outgoing.first, closing: true)
                                    }
                                }
                                .frame(height: CandidateLayout.gridHeight - CandidateLayout.height, alignment: .topLeading)
                                .padding(.leading, previous.rowInset)
                                .padding(.trailing, previous.rowTrailing)
                                if previous.showsCategories {
                                    CategoryBar(selection: previous.category, width: previous.size.width, moving: false) { _ in }
                                }
                            }
                            .frame(width: previous.size.width)
                            .fixedSize(horizontal: false, vertical: true)
                            .offset(y: previous.rowInset + CandidateLayout.height)
                            .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
            }
            .modifier(CandidateGlass())
            .modifier(StripPresence(anchor: anchor, enter: enter, exit: exit))
            .id(lifetime)
            .onChange(of: layout.category) { hovered = nil }
            .onChange(of: lifetime) { hovered = nil; hoveringChevron = false }
            .environment(\.locale, Locale(identifier: "zh-Hans"))
    }

    private var content: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if layout.isPrediction {
                    Text(selection < 0 ? "联想 ⇥" : "联想")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: CandidateLayout.predictionHintWidth)
                        .overlay(alignment: .trailing) { Rectangle().fill(rule).frame(width: pixel, height: 14) }
                        .accessibilityLabel(selection < 0 ? "联想词，按 Tab 选择" : "联想词")
                }
                rows
                    // Keep the moving highlight in the same coordinate space
                    // as its text when the outer inset changes on expansion.
                    .geometryGroup()
                    .padding(.leading, layout.rowInset)
                    .padding(.trailing, layout.expanded && !layout.more ? layout.rowInset : 0)
                if layout.expanded && layout.more {
                    scrollIndicator
                } else if layout.showsExpandButton {
                    Color.clear.frame(width: 1)
                    Button { action(.toggleExpansion) } label: {
                        Image(systemName: expandsUp ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.primary.opacity(contrast == .increased ? 0.8 : 0.54))
                            .offset(x: -0.5, y: hoveringChevron && moving ? (expandsUp ? -1.25 : 1.25) : 0)
                            .frame(width: 27, height: 26)
                            .background {
                                Circle().fill(.primary.opacity(hoveringChevron ? 0.13 : 0.055)).padding(2)
                            }
                            .animation(moving ? .smooth(duration: 0.14) : nil, value: hoveringChevron)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .onHover { hoveringChevron = $0 }
                    .accessibilityLabel("展开候选字")
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: layout.expanded ? CandidateLayout.gridHeight : CandidateLayout.height)
            .padding(.top, layout.rowInset)
            .overlay {
                if layout.rows.isEmpty {
                    Text("无候选字").font(.system(size: 16)).foregroundStyle(.secondary)
                        .fixedSize().offset(x: -0.5, y: 2.5)
                }
            }
            if layout.expanded && layout.showsCategories {
                CategoryBar(selection: layout.category, width: layout.size.width, moving: navigating) {
                    action(.categorize($0))
                }
            }
        }
    }

    private var rows: some View {
        let lines = GridMotion.rows(in: layout, first: first)
        let scroll = GridMotion(category: layout.category, first: first, expanded: layout.expanded, enabled: navigating)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(lines) { line in
                let visible = (first..<(first + 5)).contains(line.id)
                candidateRow(line, layout: layout, firstVisible: first)
                    .allowsHitTesting(visible)
                    .accessibilityHidden(!visible)
            }
        }
        .modifier(scroll)
        // The lens lives in the viewport, independent of the scrolling document.
        // At the fifth row it holds still while both inks advance underneath.
        .overlay(alignment: .topLeading) {
            if let rect = layout.focusFrame(selection: selection, row: row, start: first) {
                CandidateHighlight(target: rect, previous: previousFocus,
                                   animated: moving && exit == .immediate,
                                   spacing: animatesSpacing) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(lines) { line in
                            if abs(line.id - row) <= 2 {
                                HStack(spacing: 0) {
                                    if layout.grouped { Color.clear.frame(width: 28) }
                                    // A reversal can cross the entire row. During rapid
                                    // typing, only the selected word needs white ink.
                                    let count = layout.expanded || previousFocus != nil ? line.cells.count : selection + 1
                                    ForEach(line.cells.prefix(count)) { cell in
                                        label(cell, active: line.id == row, light: true)
                                            .animation(spacing(for: line), value: layout.expanded)
                                    }
                                }
                                .frame(height: CandidateLayout.height)
                            } else {
                                Color.clear.frame(height: CandidateLayout.height)
                            }
                        }
                    }
                    .modifier(scroll)
                }
                .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    private func spacing(for line: CandidateLayout.Row) -> Animation? {
        animatesSpacing && moving && line.id == 0
            ? .timingCurve(0.18, 0.68, 0.28, 1, duration: 0.18) : nil
    }

    private func candidateRow(_ line: CandidateLayout.Row, layout: CandidateLayout, firstVisible: Int,
                              closing: Bool = false) -> some View {
        HStack(spacing: 0) {
            if layout.grouped {
                Text(line.group ?? "").font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(width: 28, height: CandidateLayout.height)
                    .overlay(alignment: .trailing) { Rectangle().fill(rule).frame(width: pixel) }
            }
            ForEach(line.cells) { cell in
                if closing {
                    label(cell, active: false, light: false, closingEmoji: layout.category == .emoji)
                } else {
                    item(cell, active: line.id == row)
                        .animation(spacing(for: line), value: layout.expanded)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(height: CandidateLayout.height)
        .overlay(alignment: .bottom) {
            if layout.expanded, line.id >= firstVisible, line.id < min(firstVisible + 4, layout.rows.count - 1) {
                // In a group the label spans several rows, without internal rules.
                let endsGroup = layout.grouped && layout.rows.indices.contains(line.id + 1)
                    && layout.rows[line.id + 1].group != nil
                Rectangle().fill(rule).frame(height: pixel)
                    .padding(.leading, layout.grouped && !endsGroup ? 28 : CandidateLayout.margin)
                    .padding(.trailing, layout.more ? 0 : CandidateLayout.margin)
            }
        }
    }

    private var scrollIndicator: some View {
        GeometryReader { proxy in
            let total = layout.rows.count
            if total > 5 {
                let travel = proxy.size.height
                let thumb = max(20, travel * 5 / CGFloat(total))
                Color.clear
                    .overlay(alignment: .top) {
                        Capsule().fill(.primary.opacity(contrast == .increased ? 0.64 : 0.30))
                            .frame(width: CandidateLayout.thumbWidth, height: thumb)
                            .offset(y: (travel - thumb) * CGFloat(first) / CGFloat(total - 5))
                            .animation(navigating ? .easeOut(duration: 0.115) : nil, value: first)
                    }
                    .contentShape(.rect)
                    .gesture(DragGesture(minimumDistance: 0).onChanged { point in
                        let fraction = (point.location.y - thumb / 2) / max(1, travel - thumb)
                        let target = Int((max(0, min(1, fraction)) * CGFloat(total - 5)).rounded())
                        if let firstCell = layout.rows[target].cells.first { action(.scrollTo(firstCell.id)) }
                    })
            }
        }
        .frame(width: CandidateLayout.scrollWidth).padding(.vertical, CandidateLayout.focusInset)
    }

    private func word(_ cell: CandidateLayout.Cell, light: Bool) -> Text {
        guard let split = cell.completionStart else { return Text(verbatim: cell.text) }
        let typed = Text(verbatim: String(cell.text.prefix(split)))
        let extra = Text(verbatim: String(cell.text.dropFirst(split)))
            .foregroundStyle(light ? Color.white.opacity(0.82) : Color.secondary)
        return Text("\(typed)\(extra)")
    }

    @ViewBuilder private func label(_ cell: CandidateLayout.Cell, active: Bool, light: Bool,
                                    closingEmoji: Bool = false) -> some View {
        if layout.category == .emoji || closingEmoji {
            // Numbers occupy a gutter and never move or truncate the glyph.
            emojiGlyph(cell, light: light)
                .frame(width: max(1, cell.width - 14))
                .offset(x: 2.5, y: -0.5)
                .frame(width: cell.width, height: CandidateLayout.height)
                .overlay(alignment: .leading) {
                    if active {
                        Text("\(cell.number)")
                            .font(.system(size: 8, weight: light ? .medium : .regular))
                            .foregroundStyle(light ? Color.white : .secondary)
                            .padding(.leading, 6)
                    }
                }
        } else {
            wordLabel(cell, active: active, light: light)
        }
    }

    // Unicode data can be newer than the system font. Give missing glyphs
    // a readable label while preserving the actual sequence for insertion.
    @ViewBuilder private func emojiGlyph(_ cell: CandidateLayout.Cell, light: Bool) -> some View {
        if let name = cell.unsupportedEmoji {
            Text(verbatim: name)
                .font(.system(size: 10, weight: .medium))
                .lineLimit(1).minimumScaleFactor(0.7)
                .foregroundStyle(light ? Color.white : .secondary)
                .padding(.horizontal, 2).padding(.vertical, 1)
                .background(.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
        } else {
            Text(verbatim: cell.text)
                .font(.system(size: 17))
                .lineLimit(1).minimumScaleFactor(0.5)
        }
    }

    private func wordLabel(_ cell: CandidateLayout.Cell, active: Bool, light: Bool) -> some View {
        let passive = layout.isPrediction && selection < 0
        let number = cell.number
        return HStack(spacing: 5) {
            if !passive {
                Text("\(number)")
                    .font(.system(size: 8, weight: light ? .medium : .regular))
                    .foregroundStyle(light ? Color.white : .secondary)
                    .opacity(active ? 1 : 0)
                    .frame(width: 6)
                    .offset(x: light ? 0 : 0.5)
            }
            Group {
                if cell.unsupportedEmoji != nil {
                    emojiGlyph(cell, light: light)
                } else {
                    word(cell, light: light)
                }
            }
                .font(.system(size: 16, weight: .regular))
                .lineLimit(1).truncationMode(.middle)
                .foregroundStyle(light ? Color.white : .primary)
                .offset(y: -0.5)
            if let readings = cell.detail {
                Spacer(minLength: 2)
                Text(verbatim: readings)
                    .font(.system(size: 12, weight: light ? .medium : .regular))
                    .foregroundStyle(light ? Color.white : .secondary)
                    .lineLimit(1).truncationMode(.tail).padding(.trailing, 2)
            }
        }
        .geometryGroup()
        .padding(.leading, 3).padding(.trailing, 4)
        .frame(width: max(1, cell.width - 4), height: 24, alignment: passive ? .center : .leading)
        .frame(width: cell.width, height: CandidateLayout.height)
    }

    private func item(_ cell: CandidateLayout.Cell, active: Bool) -> some View {
        let chosen = selection == cell.id
        let number = cell.number
        let index = cell.id
        let missing = cell.unsupportedEmoji != nil
        let name = layout.category == .emoji || missing ? PinyinEngine.emojiName(cell.text) : nil
        let spoken = name ?? cell.text
        return Button { action(.select(index)) } label: {
            label(cell, active: active, light: false)
                .background {
                    Capsule().fill(.primary.opacity(hovered == index && !chosen ? 0.09 : 0))
                        .padding(2)
                        .animation(moving ? .easeOut(duration: 0.085) : nil, value: hovered == index)
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { inside in hovered = inside ? index : nil }
        .help(missing ? "\(spoken) · 当前字体暂不支持，选中仍会输入原表情" :
              (name ?? cell.detail).map { cell.text + "  " + $0 } ?? cell.text)
        .accessibilityLabel(active && selection >= 0 ? "\(number)，\(spoken)" : spoken)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// The departing surface is purely visual. Its old buttons never receive a
/// click, key, scroll or accessibility action during a change of sides.
@MainActor private final class DepartingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(host: NSView, frame: CGRect, level: NSWindow.Level, behavior: NSWindow.CollectionBehavior) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        animationBehavior = .none
        collectionBehavior = behavior
        self.level = level
        contentView = host
        setAccessibilityElement(false)
        setAccessibilityChildren([])
    }
}

@MainActor final class CandidatePanel: NSPanel {
    private(set) var revision: UInt64 = 0
    private var action: (InputKey) -> Void = { _ in }
    private var host = NSHostingView<CandidateStrip?>(rootView: nil)
    private var layout: CandidateLayout?
    // Keep the keyboard's hit map synchronous but present at most one snapshot
    // per main queue turn. A commit before that turn invalidates the snapshot.
    private struct Presentation {
        let level: Int
        var caret: CGRect
        let visible: CGRect
        var selection: Int
        let row: Int
        let first: Int
        let revision: UInt64
        let layout: CandidateLayout
        var change: StripUpdate
        var resolveCaret: (() -> NSRect?)?
        var frame: CGRect { CandidatePosition.frame(size: layout.size, caret: caret, visible: visible) }
        var expandsUp: Bool { CandidatePosition.above(height: layout.expansionHeight, caret: caret, visible: visible) }
        var anchor: UnitPoint {
            let next = frame
            return UnitPoint(x: min(1, max(0, (caret.minX - next.minX) / max(1, next.width))),
                             y: next.minY >= caret.maxY ? 1 : 0)
        }
    }
    private var pending: Presentation?
    private var scheduled = false
    private var requestedStructures = false
    private var last: Presentation?
    private var motion: CandidateMotion?
    private var sideChange: CandidateSideChange?
    private var departing: DepartingPanel?
    private var initialMousePolicy: Bool?
    var transitionFrame: CGRect? { departing?.frame }
    var expandsUp: Bool { last?.expandsUp == true }
    private var clock: CADisplayLink?
    private var outgoing: ClosingGrid?
    private var lifetime: UInt64 = 0
    private var enter = false
    private var restoreMousePolicy: Bool?
    var isDismissing: Bool { restoreMousePolicy != nil }
    var animationsEnabled = true
    var isResizing: Bool { motion != nil }
    private var allowsMotion: Bool {
        animationsEnabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    private var first = 0
    private weak var owner: AnyObject?
    private var scrolled: CGFloat = 0
    private var scrollRevision: UInt64?
    private var menuReadyAt: CFTimeInterval = 0
    private var inactiveMenuMonitor: Any?
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        animationBehavior = .none
        host.sizingOptions = []
        contentView = host
        // AppKit can send an inactive app a right-click with window number
        // zero, bypassing NSWindow.sendEvent. Handle only our own topmost
        // panel. No events from other applications are monitored.
        inactiveMenuMonitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] event in
            guard event.windowNumber == 0, let self, self.isVisible, !self.ignoresMouseEvents else { return event }
            let screenPoint = event.locationInWindow
            guard self.frame.contains(screenPoint),
                  NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0) == self.windowNumber,
                  let menu = self.candidateMenu(at: self.convertPoint(fromScreen: screenPoint)) else { return event }
            menu.popUp(positioning: nil, at: screenPoint, in: nil)
            return nil
        }
    }

    isolated deinit {
        if let inactiveMenuMonitor { NSEvent.removeMonitor(inactiveMenuMonitor) }
    }

    // A context menu can outlive the row while AppKit tracks it. Validate
    // the owner and visible viewport again after IMK calls and on selection.
    func candidateMenu(at locationInWindow: CGPoint) -> NSMenu? {
        guard let source = owner as? any CandidateMenuSource, let last, last.revision == revision else { return nil }
        let current = { [weak self, weak source, revision, first = last.first] in
            guard let self, let source else { return false }
            return self.owner === source && self.revision == revision && self.last?.first == first
                && self.isVisible && self.pending == nil && !self.isResizing && CACurrentMediaTime() >= self.menuReadyAt
        }
        let point = CGPoint(x: locationInWindow.x, y: frame.height - locationInWindow.y)
        guard current(), let cell = last.layout.menuCell(at: point, first: last.first),
              let actions = source.candidateMenu(at: cell.id, text: cell.text), current() else { return nil }
        return actions.menu(for: cell.text, whileCurrent: current)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) {
            if let menu = candidateMenu(at: event.locationInWindow) {
                NSMenu.popUpContextMenu(menu, with: event, for: host)
            }
            // A Control-click must never fall through to the button's commit.
            return
        }
        guard event.type == .scrollWheel else { super.sendEvent(event); return }
        guard owner != nil, let last, revision == last.revision, !last.layout.isPrediction else { return }
        // Inertia is useful in the long browser, but a flick must never
        // scroll another query, tab or client's candidates.
        if !event.momentumPhase.isEmpty, scrollRevision != revision { return }
        if event.phase == .began || scrollRevision != revision {
            scrolled = 0
            scrollRevision = revision
        }
        if last.layout.category == .emoji {
            let step = event.hasPreciseScrollingDeltas ? CandidateLayout.height : 1
            scrolled -= event.scrollingDeltaY
            let delta = Int(scrolled / step)
            guard delta != 0 else { return }
            scrolled -= CGFloat(delta) * step
            // Multiple deltas can arrive before SwiftUI presents this frame.
            let cursor = pending ?? last
            if let target = cursor.layout.rows.emojiScroll(first: cursor.first, selection: cursor.selection, by: delta) {
                first = target.first
                action(.highlight(target.selection))
            }
            return
        }
        guard event.momentumPhase.isEmpty else { return }
        scrolled += event.scrollingDeltaY
        if abs(scrolled) >= (event.hasPreciseScrollingDeltas ? 16 : 1) {
            if layout?.expanded == false { action(.toggleExpansion) }
            else { action(.page(scrolled > 0 ? -1 : 1)) }
            scrolled = 0
        }
    }

    func dismiss(for source: AnyObject, effect: StripExit = .immediate, confirmation: Int? = nil,
                 deliver: (UInt64) -> Void = { _ in }) {
        // Retire the hit map before calling into IMK. Window server work and
        // SwiftUI teardown can wait for the editor to receive the text.
        guard source === owner else { deliver(revision); return }
        if isDismissing {
            let token = revision
            deliver(token)
            if effect == .immediate, token == revision, isDismissing { finishDismissal() }
            return
        }
        let mayAnimate = effect != .immediate && !isResizing && last?.revision == revision
        pending = nil
        last = nil
        scrolled = 0
        revision &+= 1
        action = { _ in }
        layout = nil
        let token = revision
        deliver(token)
        // An IMK callback may have started another composition on this panel.
        guard token == revision, source === owner else { return }
        stopMotion()
        guard mayAnimate && isVisible && allowsMotion else { finishDismissal(); return }

        // Editing is finished. The old surface can only draw, never pick.
        restoreMousePolicy = ignoresMouseEvents
        ignoresMouseEvents = true
        // Send the text to the client before doing any SwiftUI work.
        DispatchQueue.main.async { [weak self, revision] in
            guard let self, self.revision == revision, self.isDismissing else { return }
            // Let the client receive the commit before ordering out. A new
            // spelling in this run loop can reuse the window without a flash.
            guard effect != .finishTyping, var surface = self.host.rootView else {
                self.finishDismissal()
                return
            }
            if effect == .commit, let confirmation {
                let lines = surface.layout.rows.dropFirst(surface.first).prefix(5)
                guard let line = lines.first(where: { $0.cells.contains { $0.id == confirmation } }) else {
                    self.finishDismissal()
                    return
                }
                surface.row = line.id
                surface.selection = confirmation
            }
            surface.exit = effect
            self.host.rootView = surface
            DispatchQueue.main.asyncAfter(deadline: .now() + effect.duration + 0.022) { [weak self] in
                guard let self, self.revision == revision, self.isDismissing else { return }
                self.finishDismissal()
            }
        }
    }

    private func cancelDismissal() {
        if let restoreMousePolicy {
            ignoresMouseEvents = restoreMousePolicy
            self.restoreMousePolicy = nil
        }
    }

    private func finishDismissal() {
        if isVisible { orderOut(nil) }
        cancelDismissal()
        host.rootView = nil
        owner = nil
    }

    private func prepare(for source: AnyObject, change: StripUpdate) {
        if isDismissing || source !== owner {
            if owner !== source {
                lifetime &+= 1
            }
            enter = !isVisible && change != .continuation
            cancelDismissal()
            stopMotion()
            last = nil
            scrolled = 0
        }
    }

    // Read the actual presented row, never a pending snapshot. Idle keys
    // must go to the editor if another IMK controller owns the panel.
    func predictions(for source: AnyObject) -> (cells: [CandidateLayout.Cell], selection: Int?)? {
        guard source === owner, isVisible, let last, last.revision == revision,
              last.layout.isPrediction, let cells = last.layout.rows.first?.cells, !cells.isEmpty else { return nil }
        return (cells, last.selection < 0 ? nil : last.selection)
    }

    func dismissPredictions() {
        guard let owner, layout?.isPrediction == true else { return }
        dismiss(for: owner)
    }

    func showPredictions(for source: AnyObject, words: [String], at caret: NSRect, on screen: NSScreen? = nil,
                         clientLevel: Int, limit: Int, action: @escaping (InputKey) -> Void) {
        guard let screen = screen ?? NSScreen.screens.first(where: { $0.frame.contains(caret.origin) }) else { return }
        let visible = screen.visibleFrame.insetBy(dx: 5, dy: 5)
        let suggestions = CandidateLayout(predictions: words, available: visible.width, limit: limit)
        guard suggestions.rows.first?.cells.isEmpty == false else { return }
        prepare(for: source, change: .spelling)
        owner = source
        revision &+= 1
        layout = suggestions
        first = 0
        queue(at: caret, visible: visible, clientLevel: clientLevel, row: 0, selection: -1,
              deferPresentation: false, change: .spelling, action: action)
    }

    func highlightPrediction(for source: AnyObject, at index: Int) {
        guard predictions(for: source)?.cells.indices.contains(index) == true, var update = last else { return }
        update.selection = index
        update.change = .interaction
        pending = update
        present()
    }

    func show(for source: AnyObject, session: Composition, at caret: NSRect, on display: NSScreen? = nil, clientLevel: Int,
              limit: Int, catalog: CharacterCatalog?, deferPresentation: Bool = false,
              change: StripUpdate = .interaction, resolveCaret: (() -> NSRect?)? = nil,
              action: @escaping (InputKey) -> Void) {
        guard session.expanded || !session.candidates.isEmpty else { dismiss(for: source); return }
        let screen = display ?? NSScreen.screens.first { $0.frame.contains(caret.origin) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame.insetBy(dx: 5, dy: 5) else { return }
        // Selection or expansion may supersede a spelling before the main
        // queue drains. Keep that spelling's pending placement, never another
        // editor's, and still publish the numeric hit map synchronously.
        let resolver = resolveCaret ?? (owner === source && change == .interaction ? pending?.resolveCaret : nil)
        prepare(for: source, change: change)
        if source !== owner || layout?.isPrediction == true || layout?.revision != session.revision || layout?.isWordCompletion != session.isWordCompletion
            || (layout?.size.width ?? 0) > visible.width {
            if session.expanded, !session.isWordCompletion, !requestedStructures, let catalog {
                requestedStructures = true
                Task.detached(priority: .utility) { catalog.prepareStructures() }
            }
            owner = source
            revision &+= 1
            layout = CandidateLayout(session: session, available: visible.width, limit: limit, catalog: catalog)
            first = 0
        }
        queue(at: caret, visible: visible, clientLevel: clientLevel, row: session.rowIndex, selection: session.selection,
              deferPresentation: deferPresentation, change: change, resolveCaret: resolver, action: action)
    }

    private func queue(at caret: NSRect, visible: NSRect, clientLevel: Int, row: Int, selection: Int,
                       deferPresentation: Bool, change: StripUpdate, resolveCaret: (() -> NSRect?)? = nil,
                       action: @escaping (InputKey) -> Void) {
        guard let layout else { return }
        self.action = action
        let nextLevel = max(NSWindow.Level.floating.rawValue, clientLevel + 1)
        first = max(0, min(first, row))
        if row >= first + 5 { first = row - 4 }
        pending = Presentation(level: nextLevel, caret: caret, visible: visible, selection: selection,
                               row: row, first: first, revision: revision, layout: layout,
                               change: change, resolveCaret: resolveCaret)
        if !deferPresentation { present(); return }
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.scheduled = false
            self?.present()
        }
    }

    private func present() {
        guard var update = pending, update.revision == revision, owner != nil else { return }
        pending = nil
        if let resolve = update.resolveCaret {
            update.resolveCaret = nil
            if let rect = resolve() { update.caret = rect }
            // Asking the editor for geometry can reenter IMK.
            guard pending == nil, update.revision == revision, owner != nil else { return }
        }
        let next = update.frame
        if level.rawValue != update.level { level = .init(rawValue: update.level) }
        let toggled = last.map { $0.layout.expanded != update.layout.expanded } ?? false
        // The opening surface can continue while typing or switching tabs.
        // A closing surface holds old rows, so discard it on a new spelling.
        let samePosition = last?.caret == update.caret && last?.visible == update.visible
        let continues = (sideChange?.destination ?? motion?.target) == next && samePosition && !toggled
            && (update.layout.expanded || last?.revision == revision)
        if continues, sideChange?.opening == true, last?.revision != revision {
            // A different spelling or category must never leave stale words
            // visible below. Let the existing upper resize finish in place.
            discardDepartingPanel()
        } else if !continues {
            let interrupted = sideChange
            stopMotion()
            if toggled, samePosition, update.change == .interaction, isVisible, allowsMotion,
               let previous = last, !previous.layout.isPrediction {
                if previous.anchor.y != update.anchor.y {
                    changeSides(from: previous, to: update, interrupted: interrupted)
                } else {
                    motion = CandidateMotion(from: frame, to: next, now: CACurrentMediaTime())
                }
                if motion != nil && sideChange == nil && !update.layout.expanded {
                    // Only below-row art survives closing. The new strip owns
                    // all actions, including immediate numeric selections.
                    outgoing = ClosingGrid(layout: previous.layout, first: previous.first)
                }
            }
        }
        if last?.revision != revision || last?.selection != update.selection || last?.first != update.first
            || last?.anchor != update.anchor || last?.expandsUp != update.expandsUp {
            // Only morph the very same candidates. Group labels, readings
            // and the new frequency row must never cross-fade into each other.
            let spacing = update.change == .interaction && motion != nil && sideChange == nil && last?.layout.category == .frequency
                && update.layout.category == .frequency && last?.first == 0
            render(update, animating: spacing)
        }
        last = update
        if let motion {
            if clock == nil {
                applyMotionFrame(motion.initialFrame)
                let link = displayLink(target: self, selector: #selector(advance(_:)))
                clock = link
                link.add(to: .main, forMode: .common)
            }
        } else {
            applyFrame(next)
        }
        if !isVisible { orderFrontRegardless() }
    }

    private func render(_ update: Presentation, animating: Bool) {
        let layout = update.layout
        // GridMotion translates the visible cells independently of the
        // window resize. Do not use their destination coordinates in flight.
        if let last, layout.expanded, update.change == .interaction {
            if (last.first != update.first || last.layout.category != layout.category) && allowsMotion {
                menuReadyAt = CACurrentMediaTime() + 0.14
            }
        } else {
            menuReadyAt = 0
        }
        let glide = update.change == .interaction && (last.map {
            $0.layout.category == layout.category && $0.layout.expanded == layout.expanded
                && abs($0.row - update.row) <= 1 && abs($0.first - update.first) <= 1
                && ($0.revision == revision || $0.selection == update.selection)
        } ?? false)
        let previousFocus = (glide || animating) ? last.flatMap {
            $0.layout.focusFrame(selection: $0.selection, row: $0.row, start: $0.first)
        } : nil
        host.rootView = CandidateStrip(layout: layout, selection: update.selection, row: update.row,
                                        first: update.first, action: { [weak self, revision] key in
            guard let self, self.revision == revision, self.owner != nil else { return }
            if case .scrollTo(let index) = key,
               let target = layout.rows.indexOfRow(startingAt: index) {
                self.first = target
                self.action(.highlight(index))
            } else { self.action(key) }
        }, enabled: animationsEnabled, change: update.change, enter: animationsEnabled && enter,
           lifetime: lifetime, anchor: update.anchor, expandsUp: update.expandsUp, previousFocus: previousFocus,
           animatesSpacing: animating, outgoing: outgoing)
    }

    private func changeSides(from old: Presentation, to new: Presentation, interrupted: CandidateSideChange?) {
        let opening = new.layout.expanded
        guard let change = CandidateSideChange(strip: opening ? old.frame : new.frame,
                                               grid: opening ? new.frame : old.frame, caret: new.caret,
                                               opening: opening, opacity: alphaValue, previous: interrupted),
              let resize = change.resize(now: CACurrentMediaTime()) else { return }
        motion = resize
        sideChange = change
        initialMousePolicy = ignoresMouseEvents
        // Move the rendered content instead of creating a second SwiftUI grid.
        // The old actions are invalidated by the new presentation revision.
        let previous = host
        host = NSHostingView(rootView: nil)
        host.sizingOptions = []
        contentView = host
        enter = false
        departing = DepartingPanel(host: previous, frame: frame, level: level, behavior: collectionBehavior)
    }

    private func applyMotionFrame(_ next: CGRect) {
        sideChange?.upper = next
        guard let change = sideChange, let departing else { applyFrame(next); return }
        let liveWeight = change.opening ? change.upperWeight : 1 - change.upperWeight
        let oldFrame = change.opening ? change.lower : change.upper
        if liveWeight < 1 {
            departing.alphaValue = change.opacity * (1 - liveWeight)
            if departing.frame != oldFrame { departing.setFrame(oldFrame, display: false) }
            if !departing.isVisible { departing.orderFrontRegardless() }
        } else {
            discardDepartingPanel()
        }
        // Only the destination owns the hit map. Never block the editor
        // behind an invisible strip while the upper surface folds away.
        let ignore = initialMousePolicy == true || liveWeight < 0.5
        if ignoresMouseEvents != ignore { ignoresMouseEvents = ignore }
        alphaValue = change.opacity * liveWeight
        applyFrame(change.opening ? change.upper : change.lower)
    }

    private func applyFrame(_ next: CGRect) {
        guard frame != next else { return }
        let resize = frame.size != next.size
        setFrame(next, display: false)
        if resize { invalidateShadow() }
    }

    private func discardDepartingPanel() {
        guard let sideChange, let departing else { return }
        departing.orderOut(nil)
        departing.contentView = nil
        self.departing = nil
        alphaValue = sideChange.opacity
        if let initialMousePolicy { ignoresMouseEvents = initialMousePolicy }
    }

    private func stopMotion() {
        clock?.invalidate()
        clock = nil
        discardDepartingPanel()
        initialMousePolicy = nil
        sideChange = nil
        motion = nil
        outgoing = nil
    }

    @objc private func advance(_ link: CADisplayLink) {
        guard link === clock else { return }
        guard var motion, let last, owner != nil, isVisible else { stopMotion(); return }
        let next = allowsMotion ? motion.advance(to: link.targetTimestamp) : motion.target
        self.motion = motion
        applyMotionFrame(next)
        guard link === clock else { return }
        if next == motion.target {
            let needsCleanup = outgoing != nil
            stopMotion()
            if needsCleanup && last.revision == revision { render(last, animating: false) }
        }
    }
}
