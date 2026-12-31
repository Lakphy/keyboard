import Foundation
import KeyboardCore
import KeyboardDiagnostics

/// Session-local eligibility and one visible prediction row. Comparison keys
/// are process-randomized, transient, and never passed to the recorder.
@MainActor final class SessionDiagnostics {
    let recorder: UsageRecorder
    private var epoch: UInt64 = 0
    private var blocked = false
    private var edited = false
    private var navigated = false
    private var exposure = [Int]()
    private(set) var comparing = false

    init(_ recorder: UsageRecorder) { self.recorder = recorder }
    var active: Bool { recorder.enabled && !blocked && epoch == recorder.generation }

    func begin(composing: Bool, continuing: Bool, secure: Bool) {
        if epoch != recorder.generation {
            resetContext()
            blocked = composing || continuing
            epoch = recorder.generation
        }
        if !composing {
            if !continuing { blocked = false }
            edited = false
            navigated = false
        }
        if secure { suppress() }
    }

    func resetContext() {
        exposure = []
        comparing = false
    }

    func suppress() {
        blocked = true
        resetContext()
    }

    func shown(_ cells: [CandidateLayout.Cell], editing: Bool = false) {
        guard active, !cells.isEmpty else { return }
        if !editing { recorder.record(.predictionShown) }
        exposure = cells.prefix(9).map { $0.text.hashValue }
    }

    func resumedTyping() {
        guard active, !exposure.isEmpty else { return }
        recorder.record(.predictionReplaced)
        comparing = true
    }

    func prediction(_ index: Int, key: InputKey) -> Confirmation? {
        guard active, exposure.indices.contains(index), !comparing else { return nil }
        return Confirmation(kind: .prediction, context: true, rank: index + 1,
                            method: method(key, tab: false), first: nil, comparison: [])
    }

    func record(_ event: UsageEvent) {
        if active { recorder.record(event) }
    }

    func measure(_ timing: Timing, start: UInt64?) {
        if let start, active {
            recorder.measure(timing, nanos: DispatchTime.now().uptimeNanoseconds &- start)
        }
    }

    func interaction(_ key: InputKey, result: InputResult, expanded: Bool, wasExpanded: Bool) {
        guard active else { return }
        if expanded && !wasExpanded { recorder.record(.expanded) }
        switch key {
        case .cancel where result == .clear: recorder.record(.cancelled)
        case .backspace, .deleteSyllable, .deleteForward, .undoSelection:
            if !edited && result != .pass { recorder.record(.edited); edited = true }
        case .page, .move, .scrollTo, .highlight:
            if !navigated && result == .refresh { recorder.record(.navigated); navigated = true }
        default: break
        }
    }

    /// A confirmation is short-lived, spanning the call to the host's insert.
    /// Only a verified insertion may produce an example or next-word hit.
    struct Confirmation {
        let kind: InputKind
        let context: Bool
        let rank: Int
        let method: UsageEvent
        let first: String?
        let comparison: [Int]
        var needsVerification: Bool { first != nil || !comparison.isEmpty || kind == .prediction }
    }

    func confirmation(_ choice: Composition.Choice?, key: InputKey, tab: Bool, result: InputResult,
                      context: Bool, first: String?) -> Confirmation? {
        guard active else { return nil }
        guard let choice else {
            if key == .enter, case .commit = result { recorder.record(.rawReturn) }
            return nil
        }
        if choice.segment { recorder.record(.segment) }
        guard !choice.assembled, !choice.segment, case .commit(let text) = result else { return nil }
        let kind = choice.kind
        let comparison = comparing && text.unicodeScalars.allSatisfy { $0.properties.isIdeographic } ? exposure : []
        let sample = choice.index > 0 && choice.completePair && recorder.captureChoices
            && kind.allowsSample
        return Confirmation(kind: kind, context: context, rank: choice.index + 1,
                            method: method(key, tab: tab), first: sample ? first : nil, comparison: comparison)
    }

    func inserted(_ confirmation: Confirmation, text: String, verified: Bool) {
        guard active else { return }
        resetContext()
        let c = confirmation
        if c.needsVerification && !verified {
            recorder.record(.insertionUnverified)
            if c.kind == .prediction { return }
        }
        recorder.select(c.kind, context: c.context, rank: c.rank, method: c.method)
        guard verified else { return }
        if let first = c.first {
            recorder.sample(first: first, chosen: text, rank: c.rank, kind: c.kind, context: c.context)
        }
        if !c.comparison.isEmpty {
            recorder.record(.predictionCompared)
            if let index = c.comparison.firstIndex(of: text.hashValue) {
                recorder.record(.predictionHitVisible)
                if index < 5 { recorder.record(.predictionHit5) }
                if index == 0 { recorder.record(.predictionHit1) }
            }
        }
    }

    private func method(_ key: InputKey, tab: Bool) -> UsageEvent {
        switch key {
        case .enter: .confirmedByReturn
        case .space: .confirmedBySpace
        case .select: tab ? .confirmedByTab : .confirmedByClick
        default: .confirmedByNumber
        }
    }
}

private extension Composition.Choice {
    var kind: InputKind {
        if english { return .english }
        if filtered { return .filtered }
        switch match {
        case .abbreviated:
            switch initials {
            case 2: return .initials2
            case 3: return .initials3
            case 4: return .initials4
            case 5...: return .longInitials
            default: return .mixed
            }
        case .full: return .full
        case .preferred: return .preferred
        case .partial: return .partial
        case .stroke: return .stroke
        default: return .other
        }
    }
}
