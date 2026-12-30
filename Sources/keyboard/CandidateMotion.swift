import Foundation

/// Interpolate window edges, never scale the glyphs. A window next to the
/// insertion point can grow down or up. Only interpolate within a single side.
struct CandidateMotion {
    let start: CGRect
    let target: CGRect
    private(set) var began: TimeInterval
    private var hasTicked = false
    let duration: TimeInterval
    private let pinsTop: Bool

    init?(from start: CGRect, to target: CGRect, now: TimeInterval) {
        // A narrow strip near the right edge can be entirely inside the
        // grid's horizontal span without sharing either horizontal endpoint.
        let nested = (start.minX >= target.minX && start.maxX <= target.maxX)
            || (target.minX >= start.minX && target.maxX <= start.maxX)
        guard !start.isEmpty, !target.isEmpty, start.height != target.height, nested,
              start.minY == target.minY || start.maxY == target.maxY else { return nil }
        self.start = start
        self.target = target
        began = now
        pinsTop = start.maxY == target.maxY
        // A reversal from a half-open state has less distance left to travel.
        let travel = CandidateLayout.expandedHeight - CandidateLayout.height
        let fraction = min(1, abs(target.height - start.height) / travel)
        duration = (target.height > start.height ? 0.220 : 0.205) * sqrt(fraction)
    }

    // Fast middle, soft landing, no overshoot. Invert the time component
    // of the timing curve so skipped display ticks don't extend the motion.
    static func progress(_ time: Double) -> Double {
        if time <= 0 { return 0 }
        if time >= 1 { return 1 }
        var lo = 0.0, hi = 1.0
        for _ in 0..<12 {
            let t = (lo + hi) / 2
            let u = 1 - t
            let x = 3 * u * t * (u * 0.32 + t * 0.25) + t * t * t
            if x < time { lo = t } else { hi = t }
        }
        let t = (lo + hi) / 2
        return t * t * (3 - 2 * t)
    }

    /// Lay out the first few points along with the new strip. Creating a
    /// display link and laying out the grid can cost several vertical blanks.
    /// Start its clock on the first callback instead of skipping the easing.
    var initialFrame: CGRect { frame(at: began + duration * 0.10) }

    mutating func advance(to timestamp: TimeInterval) -> CGRect {
        if !hasTicked {
            hasTicked = true
            if timestamp < began + duration { began = timestamp - duration * 0.155 }
        }
        return frame(at: timestamp)
    }

    func frame(at now: TimeInterval) -> CGRect {
        guard now < began + duration else { return target }
        guard now > began else { return start }
        let t = Self.progress((now - began) / duration)
        let left = (start.minX + (target.minX - start.minX) * t).rounded()
        let right = (start.maxX + (target.maxX - start.maxX) * t).rounded()
        let height = (start.height + (target.height - start.height) * t).rounded()
        return CGRect(x: left, y: pinsTop ? target.maxY - height : target.minY,
                      width: right - left, height: height)
    }
}

/// The lower strip and the upper grid share one display clock but never
/// sweep over the text. Drive both from the height of the upper surface so
/// a reversal can resume at exactly the same frames and opacity.
struct CandidateSideChange {
    let strip: CGRect
    let grid: CGRect
    let opening: Bool
    let opacity: CGFloat
    var upper: CGRect
    var destination: CGRect { opening ? grid : strip }
    var folded: CGRect { CGRect(origin: CGPoint(x: strip.minX, y: grid.minY), size: strip.size) }

    init?(strip: CGRect, grid: CGRect, caret: CGRect, opening: Bool, opacity: CGFloat, previous: Self?) {
        guard strip.maxY <= caret.minY - CandidatePosition.gap,
              grid.minY >= caret.maxY + CandidatePosition.gap, grid.height > strip.height,
              grid.minX <= strip.minX, strip.maxX <= grid.maxX else { return nil }
        self.strip = strip
        self.grid = grid
        self.opening = opening
        self.opacity = opacity
        upper = grid
        if let previous, previous.strip == strip && previous.grid == grid {
            upper = previous.upper
        } else if opening {
            upper = folded
        }
    }

    func resize(now: TimeInterval) -> CandidateMotion? {
        CandidateMotion(from: upper, to: opening ? grid : folded, now: now)
    }

    /// Finish the transfer early, leaving most of the opening to reveal
    /// the other rows. The lower strip moves only within the caret gap.
    var upperWeight: CGFloat {
        let progress = (upper.height - strip.height) / (grid.height - strip.height)
        let t = min(1, max(0, progress / 0.40))
        return t * t * (3 - 2 * t)
    }

    var lower: CGRect { strip.offsetBy(dx: 0, dy: (4 * upperWeight).rounded()) }
}
