import Foundation
import KeyboardCore

extension Lexicon {
    // These groups never supply ordinary word edges. Store the full initials
    // code in the low bits, and the actual syllable boundaries in the high bits.
    static let refinementPrefix = "\u{6}"
    static let longerPrefix = "\u{7}"

    static func indexCompletions(_ parts: [Substring], initials: [Substring], word: String,
                                 frequency: UInt32, groups: inout [String: [Word]]) {
        let short = initials.joined()
        let code = short.utf8.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let entry = Word(text: word, frequency: frequency, boundaries: code, match: .completion)
        if parts.count >= 3 {
            for n in 2..<parts.count {
                groups[longerPrefix + short.prefix(n), default: []].append(entry)
            }
        }
        // Expand a single onset at a time. A Cartesian product here would
        // introduce many irrelevant paths and make word lookup unbounded.
        for i in parts.indices where parts[i].utf8.count > 1 {
            var mixed = initials
            for width in 2...min(6 - parts.count, parts[i].utf8.count) {
                mixed[i] = parts[i].prefix(width)
                var reading = entry
                reading.boundaries |= Word.mask(mixed) << 32
                groups[refinementPrefix + mixed.joined(), default: []].append(reading)
            }
        }
    }

    struct Completion {
        let text: String
        let score: Double
        let lift: Double
        let mask: UInt64
    }

    func completions(_ keys: [UInt8], longer: Bool, context: String, history: UInt64,
                     model: AssociationModel, memory: ContinuationMemory?) -> [Completion] {
        let key = Array((longer ? Self.longerPrefix : Self.refinementPrefix).utf8) + keys
        let words = matches(key[...], hash: key.reduce(Self.seed, Self.step),
                            boundaries: 0, limit: longer ? 12 : 24, isFinal: true)
        guard !words.isEmpty else { return [] }
        var codes = [UInt64]()
        var wanted = Set<UInt64>(minimumCapacity: words.count)
        var proposals = [(term: UInt64, word: Word)]()
        for word in words {
            let code = word.boundaries & 0xffff_ffff
            let count = word.text.utf8.count / 3
            guard word.match == .completion, (2...4).contains(count),
                  (count > keys.count) == longer, count != keys.count,
                  word.text.utf8.count == count * 3, code > 255, code <= UInt32.max else { continue }
            let term = AssociationModel.history(word.text)
            guard term >> ((count - 1) * 16) != 0, wanted.insert(term).inserted else { continue }
            proposals.append((term, word))
            if codes.count < 8 && !codes.contains(code) { codes.append(code) }
        }
        guard !proposals.isEmpty else { return [] }
        var vectors = [UInt64: InitialsIndex.Match]()
        if let index = model.initials {
            for v in index.readings(codes, after: context, wanted: wanted) { vectors[v.word] = v }
        }
        var cues = [UInt64: Double]()
        for hint in model.suggestions(history, limit: 9) where hint.text.utf8.count >= 6 {
            cues[AssociationModel.history(hint.text)] = [0.5, 1.5, 3.5, 7][hint.source]
        }
        InitialsDomains.boost(&cues, history: history,
                              predicate: AssociationModel.predicate(before: history, context: context))
        let recent = memory?.recentWords()
        var top = [Completion]()
        for (term, word) in proposals {
            let frequency = log1p(Double(word.frequency))
            let vector = vectors[term]
            let prior = Double(vector?.prior ?? 0)
            let base = prior > 0 ? 0.4 * frequency + 0.65 * prior : 0.76 * frequency - 1.5
            let lift = Double(vector?.lift ?? 0)
            let cue = cues[term] ?? 0
            let bias = recent?.boost(term) ?? 0
            let score = base + 0.85 * lift + cue + bias
            if top.count == 2 && score <= top[1].score { continue }
            let item = Completion(text: word.text, score: score, lift: max(lift, cue, bias),
                                  mask: word.boundaries >> 32)
            if top.isEmpty || score > top[0].score { top.insert(item, at: 0) }
            else if top.count == 1 || score > top[1].score { top.insert(item, at: 1) }
            if top.count > 2 { top.removeLast() }
        }
        return top
    }
}

extension PinyinEngine {
    /// Only explicit selection commits a speculative longer word. It can
    /// teach adjacent-word memory, but never becomes a global short code.
    func collectPredictions(_ keys: [UInt8], lexicon: Lexicon, context: String, history: UInt64,
                            model: AssociationModel, match: Conversion.Match, row: [Candidate],
                            choices: inout WeightedReadings) {
        let n = keys.count
        let longer = n < 4 && !keys.contains { "aeiouv".utf8.contains($0) }
        guard longer || n >= 3 else { return }
        let options = lexicon.completions(keys, longer: longer, context: context, history: history,
                                          model: model, memory: learningEnabled ? continuationMemory : nil)
        guard let first = options.first else { return }
        let certain = first.lift >= 3 || first.score >= 13
        // A valid syllable may also be two initials with a partially typed
        // vowel. Preserve its space-bar behavior, including after a correction.
        if match == .full && !certain { return }
        if longer && !certain && row.count >= 9 {
            // Two readings agree on the entire stem, e.g. 人工 and 人工智能.
            guard let stem = row.first, stem.consumed == n, stem.text.utf8.count == n * 3,
                  first.text.hasPrefix(stem.text) else { return }
        }
        // A refined reading can resolve an otherwise ambiguous string of
        // initials. It covers every typed syllable, unlike a longer hint.
        let promote = !longer && match != .full && first.mask & 1 != 0 && first.mask >> n == 0
            && first.mask.nonzeroBitCount == first.text.utf8.count / 3
            && first.score >= 11 && first.lift >= 2.5
            && row.first?.text.unicodeScalars.allSatisfy { $0.properties.isIdeographic } == true
            && (options.count == 1 || first.score - options[1].score >= 1)
        choices.completion(first, longer: longer, floor: match == .full ? 4 : (promote ? 0 : 2))
        if !longer, match != .full, options.count > 1, first.score - options[1].score < 3 {
            choices.completion(options[1], longer: false, floor: 6)
        }
    }
}
