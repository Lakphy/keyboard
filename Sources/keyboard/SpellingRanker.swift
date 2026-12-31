import KeyboardCore
import KeyboardPinyin

/// A short-lived, immutable vote belonging to one confirmed context. Prepare
/// the handful of dictionary readings when the model returns. The key path
/// only compares bytes and can never initiate inference, I/O or a second decode.
struct SpellingRanker: Sendable {
    private let readings: [(ForecastReading, Double)]

    @concurrent static func prepare(scores: [String: Double], lexicon: Lexicon) async -> Self {
        Self(scores: scores, lexicon: lexicon)
    }

    init(scores: [String: Double], lexicon: Lexicon) {
        let words = scores.filter { (-6.5...0.001).contains($0.value) }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        readings = words.prefix(12).flatMap { word, score in
            lexicon.forecastReadings(for: word).map { ($0, score) }
        }
    }

    func apply(to composition: Composition, engine: PinyinEngine) {
        guard !readings.isEmpty, (2...24).contains(composition.raw.utf8.count),
              composition.allowsContextualRanking, let head = composition.candidates.first,
              let match = composition.primaryMatch else { return }
        let complete = head.isExactReading || match == .preferred || (match == .full && !head.isCorrection)
        let keys = ForecastReading.lookupKey(composition.raw)
        let corrections = engine.correctionEnabled && !complete && keys.count >= 4
        // Require stronger evidence to repair a typo than to choose between
        // homophones. When multiple spellings compete, favor a direct reading.
        var best: (candidate: Candidate, score: Double)?
        var lead = -Double.infinity
        for (word, logP) in readings {
            guard let kind = word.match(keys, allowInitials: !complete, allowRepair: corrections) else { continue }
            let score: Double
            switch kind {
            case .exact: score = logP
            case .abbreviated: score = logP - 1
            case .correction: score = logP - 1.75
            case .unspecified: continue
            }
            if word.text == head.text { lead = max(lead, score); continue }
            if score >= -6.5 && score > (best?.score ?? -.infinity) {
                best = (Candidate(word.text, consumed: keys.count, reading: kind), score)
            }
        }
        guard let best, best.score > lead + 1.0,
              match != .preferred || (best.candidate.isExactReading && best.score >= -4.5),
              !engine.vetoesForecast(best.candidate.text, input: composition.raw, after: composition.context) else { return }
        composition.promoteCandidate(best.candidate, revision: composition.revision)
    }
}
