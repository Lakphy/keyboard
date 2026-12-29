import SwiftUI

/// Spelling changes paint the final candidate geometry immediately. Only
/// explicit navigation can start a glide or an animated expansion.
enum StripUpdate {
    case spelling, continuation, interaction

    func exit(for effect: StripExit, inlineEdit: Bool) -> StripExit {
        self == .continuation && inlineEdit ? .finishTyping : effect
    }
}

/// Owned by the text session so a confirmed word can be followed by another
/// even after AppKit has hidden the panel. This never schedules a timer.
struct TypingCadence {
    private var previous: TimeInterval?

    mutating func record(at time: TimeInterval) -> StripUpdate {
        defer { previous = time }
        guard let previous, time - previous < 0.55 else { return .spelling }
        return .continuation
    }
}

extension CandidateLayout {
    /// Coordinates in the clipped viewport, independent of the scrolling stack.
    /// Measure from actual slots so emoji, groups, long phrases and readings
    /// use the same geometry for the highlight and for hit testing.
    func focusFrame(selection: Int, row: Int, start: Int) -> CGRect? {
        guard row >= start, rows.indices.contains(row) else { return nil }
        var x: CGFloat = grouped ? 28 : 0
        for cell in rows[row].cells {
            if cell.id == selection {
                return CGRect(x: x + Self.focusInset, y: CGFloat(row - start) * Self.height + Self.focusInset,
                              width: max(1, cell.width - 2 * Self.focusInset), height: Self.height - 2 * Self.focusInset)
            }
            x += cell.width
        }
        return nil
    }
}

enum StripExit {
    case immediate, finishTyping, commit, cancel

    var duration: Double {
        switch self {
        case .immediate, .finishTyping: 0
        case .commit: 0.105
        case .cancel: 0.085
        }
    }
}

/// Keep the full-sized text at its final position even on the first frame.
/// A fresh phrase fades in once. Only deliberate confirmations scale away.
struct StripPresence: ViewModifier {
    let anchor: UnitPoint
    let enter: Bool
    let exit: StripExit
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let entering = enter && !appeared && !reduceMotion && exit == .immediate
        let leaving = exit.duration > 0 && !reduceMotion
        let confirming = exit == .commit
        let direction: CGFloat = anchor.y == 0 ? -1 : 1
        content
            .transaction { $0.animation = nil }
            .scaleEffect(x: leaving ? (confirming ? 0.93 : 0.982) : 1,
                         y: leaving ? 0.88 : 1, anchor: anchor)
            .offset(y: direction * (leaving ? (confirming ? 1 : -2) : 0))
            .opacity(entering ? 0.82 : leaving ? 0 : 1)
            .animation(.easeOut(duration: 0.075), value: appeared)
            .animation(leaving ? .easeIn(duration: exit.duration) : nil, value: exit)
            .onAppear { if entering { appeared = true } }
    }
}

/// Two springs chase the actual measured cell, not a tab index. Each edge
/// can lead independently, so correcting a spelling keeps a fixed left edge.
struct CandidateGlide: Equatable, Sendable {
    var front: CGRect
    var tail: CGRect

    init(_ rect: CGRect) {
        front = rect
        tail = rect
    }

    var flow: CGFloat {
        tanh((front.midX - tail.midX + (front.midY - tail.midY) * 0.6) / 18)
    }

    var rect: CGRect {
        if front == tail { return front }
        let dx = abs(front.midX - tail.midX)
        let dy = abs(front.midY - tail.midY)
        let width = (front.width + tail.width) / 2
        let limit = max(1, min(15, width * 0.2))
        func reach(_ distance: CGFloat) -> CGFloat {
            limit * tanh(abs(distance) / (2 * limit))
        }
        let sideways = tanh(dx / 14)
        let vertical = tanh(dy / 8)
        let xInset = 1.1 * vertical
        let left = (front.minX + tail.minX) / 2 - reach(front.minX - tail.minX) + xInset
        let right = (front.maxX + tail.maxX) / 2 + reach(front.maxX - tail.maxX) - xInset
        let height = max(1, (front.height + tail.height) / 2 + 6 * vertical - 2.2 * sideways)
        return CGRect(x: left, y: (front.midY + tail.midY - height) / 2,
                      width: max(1, right - left), height: height)
    }

    @KeyframesBuilder<CandidateGlide>
    func path(to target: CGRect, from previous: CGRect? = nil,
              enabled: Bool, spacing: Bool) -> some Keyframes<CandidateGlide> {
        let position = rect
        let origin = previous ?? position
        let dx = target.midX - origin.midX
        let dy = target.midY - origin.midY
        let newRow = abs(dy) > CandidateLayout.height * 0.5
        // A wrap grows in from the new row's edge. Never sweep diagonally
        // through the unrelated choices between the last and first columns.
        let wraps = newRow && abs(dx) > CandidateLayout.width * 0.5
        // If another key advances along an unfinished glide, shorten the
        // response. A reversal still has time to decelerate and change course.
        let advancing = (origin.midX - position.midX) * dx + (origin.midY - position.midY) * dy > 1
        let factor = spacing ? 0.81 : advancing && !wraps ? 0.46 : 1 + min(0.22, abs(dx) / 800)
        let start = target.insetBy(dx: target.width * 0.15, dy: 1.5)
            .offsetBy(dx: target.width * (target.midX < origin.midX ? -0.15 : 0.15), dy: 0)
        KeyframeTrack(\.front) {
            travel(to: target, enabled: enabled, wrap: wraps ? start : nil,
                   spring: Spring(duration: 0.14 * factor, bounce: 0.05),
                   duration: 0.17 * factor, settle: 0.025 * factor)
        }
        KeyframeTrack(\.tail) {
            travel(to: target, enabled: enabled, wrap: wraps ? start : nil,
                   spring: Spring(duration: 0.235 * factor, bounce: 0.115),
                   duration: 0.21 * factor, settle: 0.04 * factor)
        }
    }

    @KeyframeTrackContentBuilder<CGRect>
    private func travel(to target: CGRect, enabled: Bool, wrap: CGRect?, spring: Spring,
                        duration: TimeInterval, settle: TimeInterval) -> some KeyframeTrackContent<CGRect> {
        let glide = SpringKeyframe(target, duration: duration, spring: spring)
        let rest = CubicKeyframe(target, duration: settle, endVelocity: .zero)
        if !enabled {
            MoveKeyframe(target)
        } else if let wrap {
            MoveKeyframe(wrap)
            glide
            rest
        } else {
            glide
            rest
        }
    }
}

/// The button tree, hit testing and composition are independent of the
/// presentation clock. Only one lens and its text mask change per frame.
struct CandidateHighlight<Ink: View>: View {
    let target: CGRect
    let previous: CGRect?
    let animated: Bool
    let spacing: Bool
    @ViewBuilder let ink: Ink

    var body: some View {
        let moves = animated && previous != nil
        // A new spelling draws directly from target. The first edit cancels
        // an interrupted glide, subsequent letters don't start a timeline.
        KeyframeAnimator(initialValue: CandidateGlide(previous ?? target), trigger: moves ? target : nil) { value in
            let pose = moves ? value : CandidateGlide(target)
            let rect = pose.rect
            ink
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .mask(alignment: .topLeading) {
                    Capsule().frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                }
                .background(alignment: .topLeading) {
                    SelectionGlass(rect: rect, flow: pose.flow)
                        .offset(x: rect.minX, y: rect.minY)
                }
        } keyframes: { current in
            current.path(to: target, from: previous, enabled: moves, spacing: spacing)
        }
    }
}
