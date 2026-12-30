import KeyboardCore
import SwiftUI

/// Keep one extra row at each edge. All rows come from the current layout.
/// The surrounding viewport clips the two edges, including during reversal.
struct GridMotion: ViewModifier {
    let category: CandidateCategory
    let first: Int
    let expanded: Bool
    let enabled: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func rows(in layout: CandidateLayout, first: Int) -> ArraySlice<CandidateLayout.Row> {
        layout.rows.window(window(count: layout.rows.count, first: first, expanded: layout.expanded))
    }

    nonisolated static func window(count: Int, first: Int, expanded: Bool) -> Range<Int> {
        guard expanded else { return 0..<min(count, 1) }
        let start = min(count, max(0, first))
        return max(0, start - 1)..<min(count, start + 6)
    }

    /// A coalesced wheel gesture or a scrollbar drag can skip many rows.
    /// Never expose more than the single extra row on either edge.
    nonisolated static func displacement(first: Int, position: CGFloat) -> CGFloat {
        let lead: CGFloat = first == 0 ? 0 : 1
        return min(1, max(-1, CGFloat(first) - position)) - lead
    }

    func body(content: Content) -> some View {
        let active = enabled && expanded && !reduceMotion
        content
            // Never animate individual rows into a previous cell's position.
            // Only the viewport translation should inherit the scroll motion.
            .transaction { $0.animation = nil }
            .fixedSize(horizontal: false, vertical: expanded)
            .modifier(RowTravel(first: first, active: active, animatableData: CGFloat(first)))
            .transaction(value: active ? category : nil) { $0.animation = nil }
            .animation(active ? .timingCurve(0.2, 0.72, 0.28, 1, duration: 0.115) : nil, value: first)
            .frame(height: CandidateLayout.height * (expanded ? 5 : 1), alignment: .top)
            .modifier(CategoryEntry(index: category.rawValue, active: active,
                                    animatableData: CGFloat(category.rawValue)))
            .transaction(value: active) { $0.animation = nil }
            .animation(active ? .timingCurve(0.18, 0.7, 0.24, 1, duration: 0.14) : nil, value: category)
            .clipped()
            // Clipping alone doesn't constrain hit testing. A partly visible
            // incoming cell must never cover the control strip below it.
            .contentShape(.rect)
    }

    /// SwiftUI interpolates only the presentation position. The destination,
    /// selection and keyboard hit map change synchronously with the input.
    private struct RowTravel: ViewModifier, Animatable {
        let first: Int
        let active: Bool
        nonisolated var animatableData: CGFloat

        func body(content: Content) -> some View {
            let position = active ? animatableData : CGFloat(first)
            let delta = GridMotion.displacement(first: first, position: position)
            content.offset(y: delta * CandidateLayout.height)
        }
    }

    /// Only incoming content moves. Unlike a transition, this never retains
    /// an outgoing button or a second accessibility tree.
    private struct CategoryEntry: ViewModifier, Animatable {
        let index: Int
        let active: Bool
        nonisolated var animatableData: CGFloat

        func body(content: Content) -> some View {
            let distance = active ? min(1, abs(CGFloat(index) - animatableData)) : 0
            content.offset(y: 4 * distance).opacity(1 - 0.26 * distance)
        }
    }
}

/// Two damped positions in units of tabs. Their separation stretches the
/// lens in either direction without having to restart a deformation on reversal.
struct CategoryMotion: Equatable, Sendable {
    var leading: CGFloat
    var trailing: CGFloat

    init(_ category: CandidateCategory) {
        leading = CGFloat(category.rawValue)
        trailing = leading
    }

    var center: CGFloat { (leading + trailing) * 0.5 }
    var flow: CGFloat { tanh((leading - trailing) * 2.8) }

    func frame(cell: CGFloat, height: CGFloat) -> CGRect {
        let last = CGFloat(CandidateCategory.allCases.count - 1)
        let position = min(last, max(0, center))
        let stretch = abs(flow)
        let left = max(0, position - 0.195 * stretch)
        let right = min(last + 1, position + 1 + 0.195 * stretch)
        let inset = min(height / 4, 1.1) * stretch
        return CGRect(x: left * cell, y: inset, width: (right - left) * cell, height: height - 2 * inset)
    }

    // KeyframeAnimator retains both presentation positions and velocities
    // when another key arrives. Give a long jump a little more travel time.
    @KeyframesBuilder<CategoryMotion>
    func path(to selection: CandidateCategory) -> some Keyframes<CategoryMotion> {
        let target = CGFloat(selection.rawValue)
        let factor = 1 + min(3, max(0, abs(target - center) - 1)) * 0.078
        // A timed spring may still be a fraction of a pixel off its target.
        // Ease the last fraction to rest so the lens and the label line up.
        KeyframeTrack(\.leading) {
            SpringKeyframe(target, duration: 0.22 * factor,
                           spring: Spring(duration: 0.19 * factor, bounce: 0.055))
            CubicKeyframe(target, duration: 0.045 * factor, endVelocity: 0)
        }
        KeyframeTrack(\.trailing) {
            SpringKeyframe(target, duration: 0.275 * factor,
                           spring: Spring(duration: 0.31 * factor, bounce: 0.13))
            CubicKeyframe(target, duration: 0.06 * factor, endVelocity: 0)
        }
    }
}
