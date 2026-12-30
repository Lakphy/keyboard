import Foundation

/// Two small conditional models trained offline by Tools/Language/NextRank.
/// The input is always a known candidate. No text is generated or stored.
struct ContinuationRanking {
    /// The trainer reads the same two groups in order. Fixed-size values
    /// avoid allocating a temporary array for every candidate.
    struct Features {
        let base: SIMD16<Double>
        let interaction: SIMD4<Double>

        init(_ base: SIMD16<Double>, _ interaction: SIMD4<Double>) {
            self.base = base
            self.interaction = interaction
        }
    }

    private static let conversation = Features(SIMD16(
        0.94068, -0.41414, 0.75978, 3.31810, 0.13268,
        1.16731, 0.26367, 0.25872, 0.15113, -0.36343,
        0.62930, -0.03481, 0.80452, -0.00185, -0.55709,
        -0.10931
    ), SIMD4(0.05252, 0.00892, -0.45998, 0))
    private static let article = Features(SIMD16(
        -0.33143, -0.10930, 0.14189, -0.03837, 0.08930,
        -0.58731, 1.10184, 0.79537, 0.43957, -0.08019,
        -0.29873, 0.12577, -0.18730, -1.10914, -0.21578,
        -0.22299
    ), SIMD4(-0.05655, 0.17206, 0.27899, 0))
    private static let logRanks = (1...10).map { log(10 / Double($0)) }
    private let weights: Features
    private let anchor: Double

    init(familiarity: Double, topic: Double) {
        // Common four-character runs have reliable suffix statistics.
        // Let the article model contribute more for unusual runs and
        // strong non-adjacent topic matches, while keeping a chat majority
        // in ordinary conversation.
        let strength = max(0, familiarity - 10)
        let fraction = min(0.55, max(0.05, 0.33 + 0.06 * log1p(500 * topic) - 0.035 * strength))
        let chat = Self.conversation, wiki = Self.article
        weights = Features(chat.base + fraction * (wiki.base - chat.base),
                           chat.interaction + fraction * (wiki.interaction - chat.interaction))
        anchor = min(0.95, 0.65 + 0.025 * strength)
    }

    /// Identical feature order for training and inference. Missing ranks
    /// use the sentinel 9. A suffix and a lexical trigger are not independent,
    /// so the model also sees their shared support.
    static func features(_ term: UInt64, index: Int, leader: UInt64, history: UInt64,
                         standalone: Double, suffix: Double, lexical: TopicIndex.Signal) -> Features {
        let single = term <= 65535
        let known = index < 9
        let inverse = known ? 1 / Double(index + 1) : 0
        let first = term >> (16 * (3 - (term.leadingZeroBitCount >> 4)))
        let direct = log1p(500 * lexical.adjacent)
        let topic = log1p(500 * lexical.related)
        let link = log1p(500 * suffix)
        let shared = log1p(500 * min(suffix + lexical.adjacent, lexical.related))
        let features = SIMD16<Double>(
            known ? 1 : 0, inverse, logRanks[index], single ? 1 : 0, term > UInt32.max ? 1 : 0,
            link, direct, topic, shared, min(direct, link),
            single ? log(0.01 + standalone) : 0, single ? direct : 0, single ? inverse : 0,
            term == history & 0xffff_ffff ? 1 : 0, !single && first == leader ? 1 : 0,
            single && term == history & 65535 ? 1 : 0
        )
        return Features(features, known ? SIMD4(direct, topic, link, 0) : .zero)
    }

    func score(_ values: Features, prior: Int, wholeWord: Bool) -> Double {
        // A multi-character completion saves extra keystrokes. Keep that
        // utility separate from the likelihood learned from word counts.
        let logit = (weights.base * values.base).sum() + (weights.interaction * values.interaction).sum()
        let utility = logit + (wholeWord ? 1.4 : 0)
        // An outside suggestion needs a margin to displace an existing one.
        return anchor * Self.logRanks[prior] + (1 - anchor) * utility - (prior == 9 ? 0.10 : 0)
    }
}
