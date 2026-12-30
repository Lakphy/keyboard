import KeyboardCore
import SwiftUI

/// One material for the whole window. Keep the clipping boundary inside the
/// glass so the system lens and its perimeter remain intact during resizing.
struct CandidateGlass: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)
        let dark = scheme == .dark
        content
            .clipShape(shape)
            .background {
                if opaque {
                    shape.fill(Color(nsColor: .windowBackgroundColor))
                } else {
                    Color.clear.glassEffect(.regular, in: shape)
                        .overlay {
                            shape.fill(LinearGradient(
                                colors: [.white.opacity(dark ? 0.085 : 0.16), .white.opacity(0.018),
                                         .white.opacity(dark ? 0.035 : 0.08)],
                                startPoint: .topLeading, endPoint: .bottomTrailing))
                        }
                }
            }
            .overlay {
                if contrast == .increased || opaque {
                    shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.58 : 0.19), lineWidth: 1)
                } else {
                    shape.strokeBorder(LinearGradient(
                        colors: [.white.opacity(0.62), .white.opacity(0.16), .white.opacity(0.39)],
                        startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1 / max(1, scale))
                }
            }
    }
}

private extension CandidateCategory {
    var title: String {
        switch self {
        case .frequency: "词频"
        case .radical: "部首"
        case .strokes: "笔画"
        case .emoji: "Emoji"
        case .structure: "拆字"
        }
    }
}

/// A single glass track. The five buttons take no part in the animation,
/// so the clickable boundaries never move or leave gaps between segments.
struct CategoryBar: View {
    let selection: CandidateCategory
    let width: CGFloat
    let moving: Bool
    let select: (CandidateCategory) -> Void
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovered: CandidateCategory?
    @State private var travel: (from: CandidateCategory, to: CandidateCategory)

    init(selection: CandidateCategory, width: CGFloat, moving: Bool,
         select: @escaping (CandidateCategory) -> Void) {
        self.selection = selection
        self.width = width
        self.moving = moving
        self.select = select
        _travel = State(initialValue: (selection, selection))
    }

    private let height = CandidateLayout.lensHeight
    private var cell: CGFloat { CandidateLayout.tabWidth(in: width) }

    var body: some View {
        Group {
            if moving {
                KeyframeAnimator(initialValue: CategoryMotion(travel.from), trigger: travel.to) { position in
                    bar(at: position)
                } keyframes: { current in
                    current.path(to: travel.to)
                }
            } else {
                bar(at: CategoryMotion(selection))
            }
        }
        // After settling, a fresh sequence starts at the previous tab. An
        // interrupted one still inherits the current presentation velocity.
        .onChange(of: selection) { old, new in
            travel = (moving ? old : new, new)
        }
        // The first Tab after editing both enables motion and changes the
        // selection. Keep the old stop as its starting position.
        .onChange(of: moving) { _, enabled in
            if !enabled { travel = (selection, selection) }
        }
        .padding(CandidateLayout.lensInset)
        .background {
            if opaque {
                Capsule().fill(.primary.opacity(0.10))
            } else {
                Color.clear.glassEffect(.regular, in: .capsule)
            }
        }
        .overlay {
            if contrast == .increased {
                Capsule().strokeBorder(.primary.opacity(0.5), lineWidth: 1)
            }
        }
        .padding(.top, CandidateLayout.trackGap)
        .padding(.bottom, CandidateLayout.margin)
        .frame(width: width)
    }

    private func bar(at current: CategoryMotion) -> some View {
        let rect = current.frame(cell: cell, height: height)
        return HStack(spacing: 0) {
            ForEach(CandidateCategory.allCases, id: \.self) { kind in
                Button { select(kind) } label: {
                    title(kind)
                        .foregroundStyle(.primary)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { hovered = kind }
                    else if hovered == kind { hovered = nil }
                }
                .accessibilityAddTraits(selection == kind ? .isSelected : [])
            }
        }
        .background(alignment: .leading) {
            SelectionGlass(rect: rect, flow: current.flow)
                .offset(x: rect.minX)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .overlay {
            HStack(spacing: 0) {
                ForEach(CandidateCategory.allCases, id: \.self) { kind in
                    title(kind)
                }
            }
            .foregroundStyle(.white)
            .mask(alignment: .leading) {
                Capsule().frame(width: rect.width, height: rect.height).offset(x: rect.minX)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func title(_ kind: CandidateCategory) -> some View {
        HStack(spacing: 3) {
            if kind == .emoji, cell >= 62 {
                Image(systemName: "face.smiling").accessibilityHidden(true)
            }
            Text(kind.title)
        }
        .font(.system(size: 14, weight: .semibold))
        .lineLimit(1)
        .scaleEffect(hovered == kind && kind != selection ? 1.055 : 1)
        .animation(moving ? .smooth(duration: 0.13) : nil, value: hovered)
        .frame(width: cell, height: height)
    }
}

/// A single tinted lens shared by the category track and the candidate list.
/// Its caller positions the white ink and the glass from the same rectangle.
struct SelectionGlass: View {
    let rect: CGRect
    let flow: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.displayScale) private var scale

    var body: some View {
        let accent = Color(nsColor: .controlAccentColor)
        return ZStack {
            if opaque {
                Capsule().fill(accent)
            } else {
                Color.clear.glassEffect(.regular.tint(accent), in: .capsule)
                // Nonactivating input panels can mute the system glass tint.
                // Keep a readable accent even over a light editor background.
                Capsule().fill(LinearGradient(
                    colors: [accent.opacity(0.72), accent.opacity(0.94), accent.opacity(0.84)],
                    startPoint: .top, endPoint: .bottom))
                Capsule().strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.76), .white.opacity(0.06), .white.opacity(0.33)],
                                   startPoint: UnitPoint(x: 0.5 + 0.45 * flow, y: 0),
                                   endPoint: UnitPoint(x: 0.5 - 0.45 * flow, y: 1)),
                    lineWidth: 1 / max(1, scale))
            }
        }
        .frame(width: rect.width, height: rect.height)
    }
}
