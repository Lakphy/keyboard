import Foundation
import KeyboardCore

/// Single Hanzi dominate long candidate pages. A per-conversion bitmap for
/// the basic block and Extension A avoids hashing each character as a string.
/// Phrases, symbols and supplementary characters retain Swift String equality.
private struct CandidateSet {
    private var hanzi = [UInt64](repeating: 0, count: (0xA000 - 0x3400) / 64)
    private var others: Set<String>

    init(capacity: Int) {
        others = Set(minimumCapacity: capacity)
    }

    mutating func insert(_ text: String) -> Bool {
        let count = text.utf8.count
        if (count == 3 || count == 4), let first = text.unicodeScalars.first {
            var scalar = first.value
            // Compatibility ideographs can normalize to a single unified
            // Hanzi even though their UTF-8 encodings differ.
            if (0xF900...0xFAFF).contains(scalar) || (0x2F800...0x2FA1F).contains(scalar) {
                let normalized = text.precomposedStringWithCanonicalMapping
                if normalized.utf8.count == 3, let value = normalized.unicodeScalars.first {
                    scalar = value.value
                }
            } else if count != 3 {
                return others.insert(text).inserted
            }
            if (0x3400..<0xA000).contains(scalar) {
                let offset = Int(scalar) - 0x3400
                let mask = UInt64(1) << (offset & 63)
                guard hanzi[offset >> 6] & mask == 0 else { return false }
                hanzi[offset >> 6] |= mask
                return true
            }
        }
        return others.insert(text).inserted
    }
}

/// A small per-user overlay. It never changes the shipped index.
public struct PersonalDictionary: Sendable {
    // The segmenter already knows the rolling hash. Verify actual bytes in
    // the bucket so even a collision cannot return a different spelling.
    fileprivate struct Entry: Sendable {
        var spelling: String
        var word: Word
    }
    fileprivate var entries = [UInt64: [Entry]]()
    fileprivate var lengths: UInt64 = 0

    private mutating func insert(_ spelling: String, _ word: Word) {
        lengths |= 1 << (spelling.utf8.count - 1)
        let hash = spelling.utf8.reduce(Lexicon.seed, Lexicon.step)
        entries[hash, default: []].append(Entry(spelling: spelling, word: word))
    }

    public init(_ phrases: [(code: String, text: String)] = []) {
        for (code, text) in phrases {
            let parts = code.split { $0 == " " || $0 == "'" }
            let full = parts.joined()
            guard !text.isEmpty, (1...64).contains(full.utf8.count) else { continue }
            let word = Word(text: text, frequency: 8_000_000, boundaries: Word.mask(parts), match: .exact)
            insert(full, word)
            let short = parts.map { $0.prefix(1) }
            if short.count > 1, short.joined() != full {
                insert(short.joined(),
                    Word(text: text, frequency: 1_000_000, boundaries: Word.mask(short), match: .short))
            }
        }
    }
}

public final class PinyinEngine: ContextualConversionEngine {
    public let language = "zh-Hans"
    public let lexicon: Lexicon
    public let candidatePreferences = CandidatePreferences()
    private var modelRevision: UInt64 = 0
    public var languageModel: AssociationModel? {
        didSet { modelRevision &+= 1 }
    }

    public var continuationMemory: ContinuationMemory? {
        didSet { resetAdaptation() }
    }
    private var adaptation = OnlineAdaptation()
    private var contextualModel: ContextModel?
    private var continuationScorer: ContinuationScorer?
    private var wordMixer: WordMixer?
    public var hasWordMixer: Bool { hasContinuationScorer && wordMixer != nil }
    public var hasContinuationScorer: Bool { contextualModel != nil && continuationScorer != nil }

    private let personalization: Personalization
    public var scenario: InputScenario = .general {
        didSet { if scenario != oldValue { resetPersonalContext() } }
    }
    public var suppressPersonalization = false {
        didSet { if suppressPersonalization { resetPersonalContext() } }
    }
    var usesLearning: Bool { learningEnabled && !suppressPersonalization }
    private var personalModel: PersonalModel? { usesLearning ? personalization.model : nil }

    public func configurePersonalization(directory: URL, enabled: Bool, scenarios: Bool) throws {
        try personalization.configure(directory: directory, enabled: enabled, scenarios: scenarios,
                                      learning: learningEnabled)
    }

    public func clearPersonalization() throws { try personalization.clear(learning: learningEnabled) }
    public func flushPersonalization() { personalization.model?.flush() }
    public func resetPersonalContext() { personalization.model?.terms.reset() }

    private var profileFile: URL?
    private var persistTopics = false

    private func resetAdaptation() {
        adaptation.flush()
        if !learningEnabled || !persistTopics { continuationMemory?.dropFamiliarWords() }
        adaptation = OnlineAdaptation(url: learningEnabled && persistTopics ? profileFile : nil,
                                      model: contextualModel)
    }

    /// Registration alone never reads a profile. Both permissions are required.
    public func configureAdaptation(file: URL, persist: Bool) throws {
        guard profileFile != file || persistTopics != persist else { return }
        let erase = persistTopics && !persist && profileFile == file
        profileFile = file
        persistTopics = persist
        resetAdaptation()
        if erase { try OnlineAdaptation.remove(at: file) }
    }

    public func clearAdaptation() throws {
        try adaptation.clear()
        if !(learningEnabled && persistTopics), let profileFile {
            try OnlineAdaptation.remove(at: profileFile)
        }
    }

    public func flushAdaptation() { adaptation.flush() }

    @discardableResult
    public func loadContextModel(in directory: URL) -> Bool {
        contextualModel = try? ContextModel(directory: directory)
        continuationScorer = try? ContinuationScorer(url: directory.appending(path: "fusion.kbf"))
        wordMixer = hasContinuationScorer ? try? WordMixer(in: directory) : nil
        resetAdaptation()
        modelRevision &+= 1
        return contextualModel != nil
    }

    public func predictions(after context: String, limit: Int) -> [String] {
        predictions(after: context, limit: limit, workspace: nil)
    }

    /// Number of leading Hanzi suggestions reserved by the last prediction.
    /// Capture with the row, before suspending for optional model inference.
    public private(set) var protectedContinuationPrefix = 0

    func predictions(after context: String, limit: Int, workspace: ContextWorkspace?) -> [String] {
        protectedContinuationPrefix = 0
        guard limit > 0 else { return [] }
        let history = AssociationModel.history(context)
        guard history != 0 else { return [] }
        let count = min(limit, 9)
        let local = usesLearning ? continuationMemory : nil
        let evidence = hasContinuationScorer && history >> 48 != 0 ? AssociationModel.Evidence() : nil
        let baseline = languageModel?.predictions(
            history, after: context, limit: 9, recent: local?.recentWords(), evidence: evidence
        ) ?? []
        var row = lexicon.continuations(after: context, baseline: baseline)
        var protection = baseline.first != row.first ? 1 : 0
        if let contextualModel, history >> 48 != 0 {
            let active = workspace ?? ContextWorkspace()
            if let continuationScorer, let languageModel, row.count >= 2 {
                let familiar = persistTopics ? local?.familiarWords() : nil
                let choices = ContinuationFusion.choices(row, after: context, association: languageModel,
                                                        model: contextualModel, workspace: active, evidence: evidence,
                                                        recall: continuationScorer.recall, familiar: familiar)
                continuationScorer.rerank(&row, choices: choices, protect: protection > 0, familiar: familiar)
                if (choices.first?.features[15] ?? 0) >= 2 { protection = 1 }
                if let wordMixer, let evidence {
                    let pool = WordMixer.pool(row, after: context, evidence: evidence, model: contextualModel,
                                              workspace: active, language: languageModel, memory: wordMixer.memory,
                                              expanded: wordMixer.expanded)
                    let topics = usesLearning && persistTopics
                        ? adaptation.topicScores(for: pool.map(\.word), after: context, model: contextualModel) : [:]
                    wordMixer.combine(&row, pool: pool, familiar: familiar, topics: topics, protect: protection > 0)
                    if let head = row.first, topics[head] != nil ||
                        (familiar?.strength(AssociationModel.history(head)) ?? 0) >= 1.45 {
                        protection = 1
                    }
                }
            } else if context.utf8.count > 36 {
                active.rerank(&row, after: context, model: contextualModel)
            }
        }
        if usesLearning {
            let head = row.first
            adaptation.rerank(&row, after: context, model: contextualModel)
            if head != row.first { protection = 1 }
        }
        let second = row.count > 1 ? row[1] : nil
        if let local {
            row = local.predictions(after: context, baseline: row, limit: 9, protectedPrefix: &protection)
        }
        let personal = personalModel?.predict(&row, after: context, scenario: scenario) ?? 0
        let protected = max(protection, personal)
        let removed = candidatePreferences.hasBlockedWords
            ? row.prefix(protected).filter(candidatePreferences.isBlocked).count : 0
        if candidatePreferences.hasBlockedWords { row.removeAll(where: candidatePreferences.isBlocked) }
        protectedContinuationPrefix = min(count, protected - removed)
        if row.isEmpty || count > 1, let emojis = EmojiIndex.shared?.predictions(after: context), !emojis.isEmpty {
            // Preserve a newly promoted personal continuation beside the head.
            let slot = row.count > 1 && row[1] != second ? 2 : min(1, row.count)
            row.insert(contentsOf: emojis, at: slot)
        }
        return count < row.count ? Array(row.prefix(count)) : row
    }

    /// Only call after the client has confirmed an adjacent Chinese commit.
    public func recordContinuation(after context: String, text: String) {
        guard usesLearning, !candidatePreferences.isBlocked(text), !context.isEmpty,
              AssociationModel.history(context) != 0 else { return }
        continuationMemory?.record(after: context, text: text)
    }

    public func convert(_ input: String, preceding: String, afterDeletion: Bool) -> Conversion {
        convert(input, preferComplete: afterDeletion, preceding: preceding)
    }

    public var personal = PersonalDictionary()
    public var learningEnabled = false {
        didSet {
            if learningEnabled != oldValue {
                resetAdaptation()
                learning?.setActive(learningEnabled)
                personalization.activate(learningEnabled)
            }
        }
    }
    public var correctionEnabled = true
    public static var hasEmojiData: Bool { EmojiIndex.shared != nil }
    public static func emojiName(_ glyph: String) -> String? { EmojiIndex.shared?.name(of: glyph) }
    public var catalog: CharacterCatalog?
    public var strokes: StrokeIndex?
    private let learning: LearningStore?

    public init(lexicon: Lexicon, learning: LearningStore? = nil) {
        self.lexicon = lexicon
        self.learning = learning
        self.personalization = Personalization(lexicon: lexicon)
    }

    /// Optional diagnostic examples must come from one built-in word group.
    /// This excludes user phrases, composed sentences and literal fragments.
    public func isDictionaryPair(input: String, first: String, chosen: String) -> Bool {
        guard !input.isEmpty, input.utf8.count <= 24, input.utf8.allSatisfy({ (97...122).contains($0) }),
              first.utf8.count <= 12, chosen.utf8.count <= 12 else { return false }
        let key = PinyinSpelling.lookupKey(Array(input.utf8))
        let words = lexicon.matches(key[...], hash: key.reduce(Lexicon.seed, Lexicon.step),
                                    boundaries: 0, limit: 320, isFinal: true)
        return words.contains { $0.text == first } && words.contains { $0.text == chosen }
    }

    public func accepts(_ c: Character, after input: String) -> Bool {
        if c == "'" { return !input.isEmpty }
        return c.isASCII && c.isLowercase
    }

    private static let symbols: [Character: String] = [
        ",": "，", ".": "。", "?": "？", "!": "！", ":": "：", ";": "；",
        "<": "《", ">": "》", "(": "（", ")": "）", "[": "【", "]": "】",
        "\\": "、", "\"": "“", "'": "‘", "~": "～", "^": "……", "_": "——", "$": "¥",
        "`": "·", "{": "「", "}": "」", "|": "｜", "…": "……"
    ]
    public func punctuation(_ c: Character) -> String? { Self.symbols[c] }

    public func spellingSymbol(_ c: Character) -> SpellingSymbol? {
        switch c {
        case ".": .period
        case "@", "#", "+", "-", "_", "/": .literal
        default: nil
        }
    }

    public func recordSelection(input: String, text: String) {
        if usesLearning, !candidatePreferences.isBlocked(text) { learning?.record(input: input, text: text) }
    }

    public func vetoesForecast(_ text: String, input: String, after context: String) -> Bool {
        candidatePreferences.isBlocked(text)
            || personalModel?.vetoesForecast(text, input: input, after: context, scenario: scenario) == true
    }

    /// A user-initiated edit also applies to paused stores. Open detached
    /// snapshots only for the deletion, without enabling automatic learning.
    public func deleteCandidate(_ text: String, continuationFile: URL? = nil) throws {
        guard !text.isEmpty else { return }
        try candidatePreferences.block(text)
        modelRevision &+= 1
        learning?.forget(text)
        if let continuationMemory {
            continuationMemory.forget(text)
        } else if let continuationFile {
            let paused = ContinuationMemory(url: continuationFile)
            paused.forget(text)
            paused.flush()
        }
        personalization.forget(text)
        adaptation.forget(text)
        if !learningEnabled, let profileFile {
            let paused = OnlineAdaptation(url: profileFile, model: contextualModel)
            paused.forget(text)
            paused.flush()
        }
    }

    /// Called only after a client confirms an insertion. The caller owns
    /// the single-use reversal for this specific insertion point.
    public func learnConfirmed(input: String?, text: String, after context: String,
                               rejected: String? = nil) -> (() -> Void)? {
        guard usesLearning, !candidatePreferences.isBlocked(text) else { resetPersonalContext(); return nil }
        let rejected = rejected.flatMap { candidatePreferences.isBlocked($0) ? nil : $0 }
        let spelling = input.flatMap { learning?.record(input: $0, text: text) }
        let continuation = context.isEmpty ? nil
            : continuationMemory?.learn(after: context, text: text, reversible: true)
        let feedback = adaptation.learn(text: text, after: context, model: contextualModel)
        let enhanced = personalModel?.learn(input: input, text: text, after: context, rejected: rejected,
                                            scenario: scenario, correct: correctionEnabled,
                                            isBlocked: candidatePreferences.isBlocked)
        guard spelling != nil || continuation != nil || feedback != nil || enhanced != nil else { return nil }
        return { spelling?(); continuation?(); feedback?(); enhanced?() }
    }

    // A symbol belongs to its complete name, never to a substring of a
    // sentence. Keep the Hanzi candidate first, including for homophones.
    private static let namedSymbols: [String: [String]] = [
        "摄氏度": ["°C", "℃"], "华氏度": ["°F", "℉"], "百分号": ["%"], "千分号": ["‰"],
        "等于": ["🟰", "="], "等号": ["="], "不等于": ["≠"], "约等于": ["≈"],
        "大于": [">"], "小于": ["<"], "大于等于": ["≥"], "小于等于": ["≤"],
        "加号": ["➕", "+"], "减号": ["➖", "−"], "加减号": ["±"],
        "乘号": ["✖️", "×"], "除号": ["➗", "÷"], "乘": ["✖️"], "除": ["➗"],
        "箭头": ["➡️", "→"], "左箭头": ["⬅️", "←"], "右箭头": ["➡️", "→"],
        "上箭头": ["⬆️", "↑"], "下箭头": ["⬇️", "↓"], "五角星": ["⭐️", "★", "☆"],
        "对": ["✅"], "错": ["❌"], "对勾": ["✓", "✔️"], "叉号": ["❎", "×"], "圆圈": ["⭕️", "〇"],
        "问号": ["❓", "？"], "感叹号": ["❗️", "！"], "冒号": ["："], "分号": ["；"],
        "句号": ["。"], "逗号": ["，"], "顿号": ["、"], "井号": ["#"], "星号": ["*"],
        "引号": ["“”"], "括号": ["（）"], "书名号": ["《》"], "破折号": ["——"], "省略号": ["……"]
    ]

    // A number can change a homophone's likelihood without changing the
    // ordinary frequency table (e.g. "2 hao" → "2号").
    private static let counters: Set<String> = [
        "号", "年", "月", "日", "元", "分", "秒", "岁", "个", "点", "天", "次", "人", "件", "台", "页", "万", "亿"
    ]
    public func convert(_ input: String, context: ConversionContext) -> Conversion {
        if context == .afterDeletion { return convert(input, preferComplete: true) }
        let result = convert(input)
        let length = input.utf8.count
        guard let index = result.candidates.prefix(12).firstIndex(where: {
            $0.consumed == length && Self.counters.contains($0.text)
        }), index > 0 else { return result }
        var words = result.candidates
        words.insert(words.remove(at: index), at: 0)
        return Conversion(markedText: result.markedText, candidates: words)
    }

    private typealias Route = SentenceDecoder.Route
    private typealias Edge = SentenceDecoder.Edge
    private typealias Hypothesis = SentenceDecoder.Hypothesis

    /// Revisit only the winning path. An alternate word can replace an
    /// ambiguous segment without making the user commit the prefix and retype
    /// the rest. Avoid a Cartesian product of low-probability homophones.
    private func alternatives(_ routes: [Route?], keys: [UInt8], preferComplete: Bool) -> [String] {
        guard let best = routes[0], best.end < keys.count else { return [] }
        var choices: [(score: Double, text: String)] = []
        var prefix = ""
        var start = 0
        while start < keys.count, let route = routes[start], let head = route.head,
              let tail = routes[route.end] {
            defer {
                prefix += head.text
                start = route.end
            }
            let final = route.end == keys.count
            // Do not replace isolated full characters with arbitrary
            // homophones, or override a personal dictionary choice.
            guard head.boundaries != 1 || (final && head.match == .partial) else { continue }
            let key = keys[start..<route.end]
            let matches = lexicon.matches(key, hash: key.reduce(Lexicon.seed, Lexicon.step),
                                          boundaries: head.boundaries, limit: 8, isFinal: final)
            guard matches.first?.text == head.text else { continue }
            for word in matches.dropFirst() where word.boundaries == head.boundaries {
                let relative = Double(word.frequency) / Double(head.frequency)
                let score: Double
                if word.match == head.match {
                    guard relative >= (final ? 0.1 : 0.25) else { continue }
                    score = relative
                } else if final && word.match == .partial && !preferComplete && relative >= 1 {
                    score = min(1, relative / 4)
                } else if final && head.match == .partial && word.match == .exact {
                    score = min(1, relative * 128)
                } else { continue }
                choices.append((score, prefix + word.text + tail.text))
            }
        }
        return choices.sorted { $0.score > $1.score }.prefix(2).map(\.text)
    }

    /// Segment syllables and words together. Longer strings need not be present
    /// in the lexicon. Each suffix keeps its least expensive complete path.
    public func convert(_ input: String) -> Conversion { convert(input, preferComplete: false) }

    func convert(_ input: String, preferComplete: Bool, preceding: String = "",
                 retryAfterDeletion: Bool = false, graph: SpellingGraph? = nil) -> Conversion {
        let history = AssociationModel.history(preceding)
        let empty = Conversion(markedText: input, candidates: [])
        guard !input.isEmpty, input.utf8.count <= 127 else { return empty }
        if input.utf8.first == UInt8(ascii: "u"), let strokes {
            let custom = !personal.entries.isEmpty &&
                personal.entries[input.utf8.reduce(Lexicon.seed, Lexicon.step)]?.contains { $0.spelling == input } == true
            if !custom, let result = strokes.convert(input) { return candidatePreferences.filtering(result) }
        }
        var typed: [UInt8] = []
        var ends: [Int] = []
        typed.reserveCapacity(min(64, input.utf8.count))
        ends.reserveCapacity(min(64, input.utf8.count))
        var forced: UInt64 = 0
        for (i, byte) in input.utf8.enumerated() {
            if byte == 39 {
                guard !ends.isEmpty else { return empty }
                forced |= 1 << typed.count
                ends[ends.count - 1] = i + 1
            } else {
                guard (97...122).contains(byte), typed.count < 64 else { return empty }
                typed.append(byte)
                ends.append(i + 1)
            }
        }
        let keys = PinyinSpelling.lookupKey(typed, boundaries: forced)
        let literalShortcuts = !personal.entries.isEmpty && typed != keys
        let n = keys.count
        guard n > 0 else { return empty }
        let activeGraph = forced == 0 ? graph : nil
        activeGraph?.update(keys)
        // Save cheap alternative boundaries, using the backwards costs as
        // lookahead for a second, left-to-right pass. No text is copied here.
        var edges = [[Edge]](repeating: [], count: languageModel != nil ? n : 0)
        var routes = [Route?](repeating: nil, count: n + 1)
        routes[n] = Route(cost: 0, text: "", mask: 0, end: n, head: nil)
        var full: [Word] = []
        var personalized = false
        var shorter: [(end: Int, words: [Word])] = []
        lexicon.withLookup { lookup in
            for start in (0..<n).reversed() {
                var hash = Lexicon.seed
                var typedHash = Lexicon.seed
                // A user spelling can be absent from the compiled prefix table.
                // Keep those lengths reachable even after v/u normalization.
                let lengths = (lexicon.prefixes?.lengths(keys, from: start) ?? UInt64.max) | personal.lengths
                let last = min(n, start + 64 - lengths.leadingZeroBitCount)
                for i in start..<last {
                    hash = Lexicon.step(hash, keys[i])
                    if literalShortcuts { typedHash = Lexicon.step(typedHash, typed[i]) }
                    if lengths & (1 << (i - start)) == 0 { continue }
                    let end = i + 1
                    if start > 0 && routes[end] == nil { continue }
                    let key = keys[start..<end]
                    // A single initial immediately before literal v can
                    // resolve the same way it would at the end of a word.
                    let final = end == n || (key.count == 1 && keys[end] == UInt8(ascii: "v")
                        && routes[end] != nil && routes[end]?.head == nil)
                    let mask = (forced >> start) & (UInt64.max >> (64 - key.count))
                    let limit = start == 0 ? 320 : (preferComplete && end == n ? 12 : 1)
                    var matches: [Word] = []
                    var selected: Word?
                    // A literal shortcut such as "jv" takes precedence over
                    // the equivalent Pinyin spelling in the personal lexicon.
                    if personal.lengths & (1 << (key.count - 1)) != 0,
                       let custom = (literalShortcuts ? personal.entries[typedHash] : nil) ?? personal.entries[hash] {
                        let words = custom.lazy.filter {
                            $0.word.boundaries & mask == mask && ($0.spelling.utf8.elementsEqual(key)
                                || (literalShortcuts && $0.spelling.utf8.elementsEqual(typed[start..<end])))
                        }
                        // A personal entry always ranks above built-in words.
                        // Only the visible prefix needs both candidate lists.
                        if start != 0 {
                            selected = words.first?.word
                        } else {
                            _ = lookup(key, hash, mask, limit, final, end < n, &matches)
                            let entries = words.prefix(128).map(\.word)
                            if end == n && !entries.isEmpty { personalized = true }
                            matches.insert(contentsOf: entries, at: 0)
                            selected = matches.first
                        }
                    }
                    if selected == nil {
                        if let activeGraph, !final {
                            selected = activeGraph.lookup(key, hash: hash, using: lookup, words: &matches)
                        } else {
                            selected = lookup(key, hash, mask, limit, final, start == 0 && end < n, &matches)
                        }
                    }
                    guard let first = selected else { continue }
                    // A lone v is literal, not the beginning of a brand name
                    // such as VSCode. Explicit shortcuts still work.
                    if key.count == 1 && key.first == UInt8(ascii: "v") && first.match == .partial { continue }
                    if start == 0 {
                        if end == n {
                            full = matches
                        } else if first.match == .exact || (first.match == .short && routes[end] != nil) {
                            shorter.append((end, matches))
                        }
                    }
                    guard let next = routes[end] else { continue }
                    // When the user deletes the end of a syllable, prefer a
                    // complete reading of the remainder to restoring the letter
                    // they just deleted. Partial words remain selectable below.
                    let primary: Word
                    if preferComplete && end == n && first.match == .partial && first.boundaries != 1 {
                        guard let complete = matches.first(where: { $0.match == .exact }) else { continue }
                        primary = complete
                    } else { primary = first }
                    let penalty: Double
                    switch primary.match {
                    case .exact: penalty = 0
                    case .short:
                        // Full syllables in a mixed spelling carry no abbreviation
                        // penalty. Adjacent boundaries mark one-letter initials.
                        let following = (first.boundaries >> 1) | (1 << (key.count - 1))
                        let initials = (first.boundaries & following).nonzeroBitCount
                        let syllables = first.boundaries.nonzeroBitCount
                        // A mixed spelling with a whole syllable and multiple
                        // initials is much stronger evidence than bare initials.
                        // Don't split a common word into a prefix + stray onset.
                        if syllables >= 3 && syllables > initials && key.count >= syllables + 2 {
                            penalty = 1 + Double(initials) * 1.5
                        } else {
                            penalty = 5 + Double(initials) * 2.6
                        }
                    case .partial:
                        // A typed stem carries more evidence than a bare initial.
                        // Keep the preceding word intact while the final syllable
                        // is being composed, e.g. "zhong wen sh".
                        if first.boundaries != 1 {
                            penalty = 4
                        } else {
                            penalty = key.count == 1 ? 9 : 3.5
                        }
                    case .completion: continue
                    }
                    // Word-final 儿 is commonly an erhua suffix. Only prefer it
                    // within a dictionary word, never for standalone "er".
                    let suffixBonus: Double = end == n && primary.match == .exact &&
                        primary.boundaries != 1 && primary.text.hasSuffix("儿") ? 2.5 : 0
                    // An attested whole reading is stronger evidence than a
                    // split through one very common homophone. Keep the boost
                    // bounded so rare names cannot monopolize short inputs.
                    let whole: Double = start == 0 && end == n && primary.match == .exact
                        && primary.boundaries.nonzeroBitCount >= 3 && primary.frequency >= 50 ? 2.5 : 0
                    let cost = next.cost + 19 - log(Double(max(1, primary.frequency))) + penalty - suffixBonus - whole
                    if !edges.isEmpty {
                        edges[start].append(Edge(end: end, cost: cost, head: primary))
                    }
                    if cost < (routes[start]?.cost ?? .infinity) {
                        routes[start] = Route(cost: cost, text: primary.text + next.text,
                                              mask: (primary.boundaries << start) | next.mask,
                                              end: end, head: primary)
                    }
                }
                // In mixed spelling an initial can precede an independent
                // word, without the two being listed as a dictionary phrase.
                // Only borrow a one-letter prefix where no complete syllable
                // fits. Never chain synthetic initials through literal input.
                if !edges.isEmpty, !preferComplete, n > 4, start + 1 < n,
                   let next = routes[start + 1], let suffix = next.head,
                   suffix.match == .exact || next.end > start + 2,
                   !edges[start].contains(where: { $0.head.match == .exact }),
                   !"aeiouv".utf8.contains(keys[start]) {
                    let key = keys[start...start]
                    var unused: [Word] = []
                    if let initial = lookup(key, Lexicon.step(Lexicon.seed, keys[start]), 0, 1, true, false, &unused),
                       initial.match == .partial, initial.boundaries == 1,
                       initial.text.unicodeScalars.first?.properties.isIdeographic == true {
                        let cost = next.cost + 24 - log(Double(max(1, initial.frequency)))
                        edges[start].append(Edge(end: start + 1, cost: cost, head: initial))
                        if routes[start] == nil {
                            routes[start] = Route(cost: cost, text: initial.text + next.text,
                                                  mask: (1 << start) | next.mask, end: start + 1, head: initial)
                        }
                    }
                }
                // An isolated v inside otherwise valid Pinyin can be literal.
                // Only fill a missing route. Keep real syllables, custom codes
                // and English matches ahead of this mixed reading.
                if start > 0, keys[start] == UInt8(ascii: "v"), routes[start] == nil,
                   keys[start - 1] != UInt8(ascii: "l"), keys[start - 1] != UInt8(ascii: "n"),
                   forced & (1 << start) == 0, let tail = routes[start + 1] {
                    routes[start] = Route(cost: tail.cost + 40, text: "v" + tail.text,
                                          mask: (1 << start) | tail.mask, end: start + 1, head: nil)
                }
            }
        }
        // Deleting the initial of a syllable can leave a bare i, u or v.
        // Keep it literal and let the remaining syllables be converted.
        // Real words, personal entries and full stroke codes win first.
        if routes[0] == nil, full.isEmpty, n > 1, forced == 0,
           keys[0] == UInt8(ascii: "i") || keys[0] == UInt8(ascii: "u") || keys[0] == UInt8(ascii: "v"),
           let tail = routes[1], tail.text.unicodeScalars.first?.properties.isIdeographic == true {
            routes[0] = Route(cost: tail.cost + 40, text: String(input.prefix(1)) + tail.text,
                              mask: 1 | tail.mask, end: 1, head: nil)
        }
        if routes[0] == nil, full.isEmpty, n > 1, input.allSatisfy({ $0 == "v" }) {
            let marked = Array(repeating: "v", count: n).joined(separator: " ")
            return Conversion(markedText: marked, candidates: [Candidate(marked, consumed: n)])
        }
        if preferComplete && routes[0] == nil {
            return convert(input, preferComplete: false, preceding: preceding, retryAfterDeletion: true)
        }
        var result: [Candidate] = []
        let capacity = full.count + shorter.reduce(8) { $0 + $1.words.count }
        result.reserveCapacity(capacity)
        var seen = CandidateSet(capacity: capacity)
        func add(_ text: String, _ end: Int) {
            if seen.insert(text) { result.append(Candidate(text, consumed: ends[end - 1])) }
        }
        // Explicit entries take precedence, including when an older selection
        // was saved for this spelling before the shortcut existed.
        let preference = usesLearning && !personalized ? learning?.ranking(for: input) : nil
        let stored = preference?.words ?? []
        // A prior initials choice is evidence, not a new dictionary shortcut.
        // Run the full context decoder even on a learned code. Otherwise
        // a one-off choice suppresses retrieval for every subsequent topic.
        let contextualChoice: String?
        if let prior = stored.first, personalModel != nil, !preferComplete, !retryAfterDeletion,
           history != 0, languageModel?.initials != nil, (2...4).contains(n), forced == 0, typed == keys,
           prior.utf8.count == n * 3, full.first?.match == .short,
           full.first?.boundaries.nonzeroBitCount == n, !full.contains(where: { $0.match == .exact }) {
            contextualChoice = prior
        } else { contextualChoice = nil }
        let learnedWords = contextualChoice == nil ? stored : []
        let learned = learnedWords.first
        if let learned {
            // A global preference for "bj" must not suppress a different
            // reading with strong local evidence. Keep both available.
            if history != 0, !preferComplete, !retryAfterDeletion, forced == 0,
               (2...4).contains(n), full.first?.match == .short,
               full.first?.boundaries.nonzeroBitCount == n, let model = languageModel, model.initials != nil {
                var eligible = lexicon.rankInitials(keys, words: full, after: preceding, history: history,
                                                    model: model, minimumScore: 12)
                if !eligible.isEmpty, let memory = continuationMemory {
                    // A reading learned through full Pinyin may be outside
                    // this spelling's personal choices, and vice versa.
                    for word in learnedWords where !eligible.contains(word) && full.contains(where: {
                        $0.match == .short && $0.boundaries.nonzeroBitCount == n && $0.text == word
                    }) {
                        eligible.append(word)
                    }
                    adaptation.rerank(&eligible, after: preceding, model: contextualModel)
                    memory.prioritize(&eligible, after: preceding)
                }
                if let first = eligible.first { add(first, n) }
            }
            add(learned, n)
        }
        func addNamedSymbols(_ text: String) {
            if let symbols = Self.namedSymbols[text] {
                for symbol in symbols { add(symbol, n) }
            }
        }
        var rescored: [Hypothesis] = []
        var initials = [String]()
        var secondaryInitials = [String]()
        var protectsFirst = preferComplete || retryAfterDeletion || forced != 0
        if !personalized, learned == nil, let model = languageModel, !edges.isEmpty,
           let best = routes[0], let head = best.head, best.end < n || history != 0 {
            let memory = usesLearning && !preferComplete && !retryAfterDeletion && forced == 0
                ? continuationMemory : nil
            var familiar: InitialsIndex.FamiliarMatches?
            if history != 0, (2...5).contains(n) {
                let exact = full.contains { $0.match == .exact }
                let pure = best.end == n && head.match == .short
                    && head.boundaries.nonzeroBitCount == n && head.text.utf8.count == n * 3
                // "sh", "ch" and "zh" can also be the beginnings of single
                // syllables. A strong word competes only before any deletion.
                let retroflex = n == 2 && keys[1] == 104 && [99, 115, 122].contains(keys[0])
                if !exact, pure || retroflex, persistTopics, typed == keys, n <= 4, model.initials != nil,
                   let profile = memory?.familiarWords(), !profile.isEmpty {
                    familiar = InitialsIndex.FamiliarMatches(profile)
                }
                if !exact && pure {
                    let cached = n <= 4 ? activeGraph?.evidence(after: preceding, model: model, version: modelRevision) : nil
                    initials = lexicon.rankInitials(keys, words: full, after: preceding, history: history,
                                                   model: model, cachedEvidence: cached, familiar: familiar)
                } else if !preferComplete, model.initials != nil, n <= 4, keys == typed,
                          head.text.utf8.first.map({ $0 >= 128 }) == true {
                    if !exact && (retroflex || (n >= 3 && head.match != .exact)) {
                        let list = lexicon.rankInitials(keys, words: full, after: preceding, history: history,
                                                       model: model, minimumScore: retroflex ? 12 : 4,
                                                       cachedEvidence: activeGraph?.evidence(
                                                           after: preceding, model: model, version: modelRevision),
                                                       familiar: familiar)
                        if retroflex { initials = Array(list.prefix(3)) }
                        else { secondaryInitials = Array(list.prefix(2)) }
                    } else if exact && n == 2 && head.boundaries == 1 {
                        // An exact syllable always wins. At most one additional
                        // word can appear with a strong contextual or dictionary cue.
                        secondaryInitials = lexicon.secondaryInitials(keys, after: preceding, history: history,
                                                                     model: model)
                    }
                }
            }
            if !initials.isEmpty, let familiar, !familiar.readings.isEmpty {
                if promoteFamiliar(&initials, length: n, after: preceding, matches: familiar) { protectsFirst = true }
            }
            if memory?.prioritize(&initials, after: preceding) == true { protectsFirst = true }
            if let first = initials.first {
                add(first, n)
            } else {
                let decoder = SentenceDecoder(lexicon: lexicon, model: model, memory: memory)
                activeGraph?.beginSentence(after: preceding, version: modelRevision)
                rescored = decoder.decode(edges: edges, routes: routes, keys: keys, history: history,
                                          preceding: preceding, expandTail: !preferComplete && !retryAfterDeletion && forced == 0,
                                          graph: activeGraph)
                if let best = rescored.first { add(best.text, n) }
            }
        }
        if let best = routes[0] {
            add(best.text, n)
            if best.head?.match == .exact && best.end == n { addNamedSymbols(best.text) }
        }
        for word in initials.dropFirst() { add(word, n) }
        for word in secondaryInitials { add(word, n) }
        for word in learnedWords.dropFirst() { add(word, n) }
        // Keep the ordinary single-character choice. A suggested whole word
        // must not become a global one-letter shortcut when the user picks it.
        if n == 1, history != 0, !personalized, learned == nil, forced == 0,
           !preferComplete, routes[0]?.head?.match == .partial, !result.isEmpty,
           ![105, 117, 118].contains(keys[0]), let model = languageModel {
            var added = 0
            for word in model.predictions(history, after: preceding, limit: 9) {
                guard lexicon.startsWithInitial(word, keys[0]), seen.insert(word) else { continue }
                result.append(Candidate(word, consumed: 1, isSupplementary: true))
                added += 1
                if added == 2 { break }
            }
        }
        // Keep a matching mixed abbreviation visible while the last syllable
        // is still a stem. Further alternatives must be competitive.
        if !preferComplete, full.first?.match == .partial,
           let alias = full.first(where: { $0.match == .short && $0.frequency >= 500 }) {
            add(alias.text, n)
        }
        if let winner = rescored.first {
            // When two complete dictionary words form the whole input, keep
            // a lexical correction beside the statistical reading. Otherwise
            // variants of the same chatty prefix can monopolize the first row.
            if let route = routes[0], let first = route.head, first.match == .exact, first.boundaries != 1,
               let tail = routes[route.end], tail.end == n, let second = tail.head,
               second.match == .exact, second.boundaries != 1,
               let alternate = alternatives(routes, keys: keys, preferComplete: preferComplete).first {
                add(alternate, n)
            }
            let extra = !winner.complete && n >= 7 && !preferComplete && !retryAfterDeletion && forced == 0
            for item in rescored.dropFirst().prefix(extra ? 7 : 4) where item.cost <= winner.cost + 8 {
                add(item.text, n)
            }
        }
        if let best = routes[0], let completion = full.first(where: {
            $0.match == .completion && $0.text.hasPrefix(best.text)
        }) { add(completion.text, n) }
        // A valid shorter reading can hide a much more frequent unfinished
        // phrase. Keep both on page one, without changing the default reading.
        if !preferComplete, let head = full.first, head.match == .exact,
           let pending = full.first(where: {
               $0.match == .partial && $0.boundaries == head.boundaries && $0.boundaries != 1
                   && $0.frequency > head.frequency
           }) { add(pending.text, n) }
        for item in full.prefix(4) where item.match == .exact {
            add(item.text, n)
            if item.text != routes[0]?.text { addNamedSymbols(item.text) }
        }
        if result.count < 4 {
            for text in alternatives(routes, keys: keys, preferComplete: preferComplete) { add(text, n) }
        }
        // For a complete sentence, retain direct dictionary alternatives
        // before filling any remaining first-page space with homophones.
        if n >= 7, result.count < 9, !preferComplete, !retryAfterDeletion, forced == 0,
           let winner = rescored.first, winner.complete, winner.mask.nonzeroBitCount >= 4 {
            for item in rescored.dropFirst(5).prefix(3) where item.cost <= winner.cost + 8 {
                add(item.text, n)
                if result.count == 9 { break }
            }
        }
        let hasExact = full.contains { $0.match == .exact }
        if !hasExact {
            if full.first?.match == .partial, let abbreviation = full.first(where: { $0.match == .short }) {
                for item in full.prefix(4) { add(item.text, n) }
                add(abbreviation.text, n)
            }
            for item in full.prefix(7) where item.match != .completion { add(item.text, n) }
        }
        // The page-one correction must stop at a syllable boundary. "xia"
        // remains available later, without displacing "西安" for "xian".
        var segmentation = (initials.isEmpty ? (rescored.first?.mask ?? routes[0]?.mask ?? 0)
                            : (UInt64(1) << n) - 1) | forced
        for (end, words) in shorter.reversed() where words.first?.match == .exact {
            if routes[0] != nil && segmentation & (1 << end) == 0 { continue }
            // Offer a plausible second reading of a two-syllable phrase
            // before falling back to candidates that consume only one syllable.
            // Restrict this to frequent independent words to avoid generating
            // arbitrary character pairs from the long tail of the dictionary.
            if result.count < 4, segmentation.nonzeroBitCount == 2,
               let lead = words.first, lead.frequency >= 100_000,
               let phrase = routes[0]?.text, phrase.count == 2, phrase.hasPrefix(lead.text),
               let last = phrase.last, lead.text.count == 1 {
                let tail = keys[end...]
                let hash = tail.reduce(Lexicon.seed, Lexicon.step)
                let endings = lexicon.matches(tail, hash: hash, boundaries: 0, limit: 2, isFinal: true)
                if endings.count == 2, endings[0].text == String(last),
                   endings[1].match == .exact, endings[1].text.count == 1,
                   endings[1].frequency >= max(5_000, endings[0].frequency / 8) {
                    add(lead.text + endings[1].text, n)
                }
            }
            // Keep the user's current reading available for partial selection,
            // even when the most common isolated character is different.
            if let phrase = routes[0]?.text, let matching = words.first(where: {
                $0.match == .exact && phrase.hasPrefix($0.text)
            }) { add(matching.text, end) }
            for item in words.prefix(4) where item.match == .exact { add(item.text, end) }
            break
        }
        for item in full {
            add(item.text, n)
        }
        for (end, words) in shorter.reversed() {
            for item in words where item.match == .exact { add(item.text, end) }
        }
        // The cheapest path may join several words. Protect both a complete
        // dictionary reading and a sentence made entirely of full readings.
        func spellsSentence() -> Bool {
            var start = 0
            while start < n {
                guard let step = routes[start], step.head?.match == .exact else { return false }
                start = step.end
            }
            return true
        }
        var match: Conversion.Match
        if learned != nil || personalized {
            match = .preferred
        } else if !initials.isEmpty {
            match = .abbreviated
        } else if let first = routes[0], first.head == nil {
            match = .literalPrefix
        } else if hasExact || (rescored.first?.complete ?? spellsSentence()) {
            match = .full
        } else if let head = full.first, let first = head.text.utf8.first, first >= 128,
                  head.match == .short || head.match == .partial,
                  routes[0]?.end == n || head.frequency >= 100 {
            // Common aliases and unfinished phrases deserve the same
            // protection even when the segmenter chose a different path.
            // Use the compiler's threshold for frequent phrase prefixes.
            match = head.match == .short ? .abbreviated : .partial
        } else {
            match = .fallback
        }
        // The primary spelling still owns caret movement, Return, filters
        // and the English mixer's protection policy. Correct candidates only.
        var choices = WeightedReadings(count: n)
        if correctionEnabled, !preferComplete, !retryAfterDeletion, forced == 0,
           !personalized, learned == nil, initials.isEmpty, secondaryInitials.isEmpty,
           (4...32).contains(n) {
            collectCorrections(row: result, keys: keys, routes: routes, full: full, match: match,
                               history: history, choices: &choices)
        }
        if history != 0, !preferComplete, !retryAfterDeletion, forced == 0,
           (2...5).contains(n), match != .preferred, match != .literalPrefix,
           typed == keys, !result.isEmpty, let model = languageModel {
            collectPredictions(keys, lexicon: lexicon, context: preceding, history: history,
                               model: model, match: match, row: result, choices: &choices)
        }
        if let mask = choices.resolve(&result, beam: rescored) {
            segmentation = mask
            match = .abbreviated
        }
        // Only compare complete, equal-length alternatives for ambiguous input.
        // The explicit dictionary, learned shortcuts and literal spellings win.
        if history != 0, !preferComplete, !retryAfterDeletion, forced == 0,
           !personalized, learned == nil, match == .abbreviated, typed == keys, (2...5).contains(n) {
            if let contextualModel, preceding.utf8.count >= 12 {
                (activeGraph?.longContext ?? ContextWorkspace()).rerank(&result, length: n, after: preceding,
                                                                          model: contextualModel)
            }
            if usesLearning {
                let before = result.first?.text
                adaptation.rerank(&result, length: n, after: preceding, model: contextualModel)
                if result.first?.text != before { protectsFirst = true }
            }
        }
        if !personalized, !preferComplete, !retryAfterDeletion, forced == 0, n >= 2,
           match != .literalPrefix, let model = personalModel {
            if let prior = contextualChoice {
                if let i = result.firstIndex(where: { $0.text == prior }) {
                    if i > 4, result[i].consumed == n, !result[i].isSupplementary {
                        result.insert(result.remove(at: i), at: 4)
                    }
                } else {
                    result.insert(Candidate(prior, consumed: n), at: min(4, result.count))
                }
            }
            if learned == nil { model.terms.promote(&result, input: input) }
            // A repair may consume every key while still being a typo path.
            // Keep decoder floors when an exact word or sentence is available.
            if hasExact || match != .full {
                let personalLead = model.rank(&result, input: input, after: preceding,
                                              scenario: scenario, learned: learned != nil) { word in
                    !hasExact || full.contains { $0.match == .exact && $0.text == word }
                }
                if personalLead { protectsFirst = true }
            }
        }
        if let prior = contextualChoice, result.first?.text == prior { protectsFirst = true }
        // Match.full also covers sentences decoded from multiple words.
        // Mark a direct whole-word reading separately from those and repairs.
        if hasExact, let head = result.first, !head.isCorrection, !head.isSupplementary,
           head.consumed == n, full.contains(where: { $0.match == .exact && $0.text == head.text }) {
            result[0] = Candidate(head.text, consumed: head.consumed, reading: .exact)
        }
        // A single use of a full spelling in another sentence should not
        // lock every future context to that homophone. Keep .preferred for
        // language mixing and require a stronger, exact challenger downstream.
        if match == .preferred, history == 0 || preference?.single != true || result.first?.isExactReading != true {
            protectsFirst = true
        }
        // Symbols are presentation choices. Keep every decoding, correction
        // and personal ranking stage independent of the Unicode repertoire.
        if n >= 2, let top = result.first, Self.namedSymbols[top.text] == nil, let emoji = EmojiIndex.shared {
            let key = typed == keys && forced == 0 ? input : String(decoding: keys, as: UTF8.self)
            let symbols = emoji.suggestions(for: top, key: key, consumed: input.utf8.count,
                                            after: preceding, match: match)
            let slot = choices.hasCompetingRepair ? 2 : 1
            for symbol in symbols.prefix(3 - slot).reversed() where symbol != top.text {
                // Reuse the decoder's deduplication set. Only a preexisting
                // symbol requires scanning a potentially long homophone row.
                if !seen.insert(symbol), let i = result.firstIndex(where: { $0.text == symbol }) {
                    result.remove(at: i)
                }
                result.insert(Candidate(symbol, consumed: input.utf8.count, isSupplementary: true),
                              at: min(slot, result.count))
            }
        }
        var marked: [UInt8] = []
        marked.reserveCapacity(input.utf8.count + segmentation.nonzeroBitCount)
        // Multiple apostrophes impose one boundary but each occupies a
        // position in the marked text, including after the final syllable.
        var letter = 0
        for byte in input.utf8 {
            if byte != 39 {
                if letter > 0 && segmentation & (1 << letter) != 0 { marked.append(32) }
                letter += 1
            }
            marked.append(byte)
        }
        return candidatePreferences.filtering(Conversion(markedText: String(decoding: marked, as: UTF8.self),
                                                         candidates: result, match: match, protectsFirst: protectsFirst))
    }
}

private extension PinyinEngine {
    /// Score only independently verified, same-length dictionary readings.
    /// A stored phrase cannot invent a pronunciation or preempt a shortcut.
    private func promoteFamiliar(_ row: inout [String], length: Int, after context: String,
                                 matches: InitialsIndex.FamiliarMatches) -> Bool {
        let familiar = matches.profile
        let verified = matches.readings.compactMap { term in
            InitialsIndex.text(term.word, length: length).map { (term, $0) }
        }
        if let head = row.first, !context.hasSuffix(head), verified.contains(where: { $0.1 == head }) { return true }
        let topics = adaptation.topicScores(for: verified.map { $0.1 }, after: context, model: contextualModel)
        var best: (word: String, gain: Float, target: Int)?
        for (reading, word) in verified where !context.hasSuffix(word) {
            let previous = row.firstIndex(of: word) ?? row.count
            let strength = familiar.strength(reading.word)
            let bonus = familiar.boost(reading.word, mentioned: context.contains(word))
            let topic = topics[word] ?? 0
            let gain = max(bonus, topic) + min(0.8, max(-0.5, reading.lift * 0.16)) - 0.065 * Float(previous)
            let target: Int
            if strength >= 1.45 && gain >= 1.30 && (previous < 5 || topic >= 2.4) {
                target = 0
            } else if gain >= 0.72 {
                target = 1
            } else if gain >= 0.16 {
                target = 4
            } else if strength > 0.6 && reading.lift >= -1 {
                target = 7
            } else { continue }
            guard (target < previous), gain > (best?.gain ?? -.infinity) else { continue }
            best = (word, gain, target)
        }
        guard let best else { return false }
        row.removeAll { $0 == best.word }
        row.insert(best.word, at: min(row.count, best.target))
        return best.target == 0
    }

    private func collectCorrections(row result: [Candidate], keys: [UInt8], routes: [Route?], full: [Word],
                                    match: Conversion.Match, history: UInt64, choices: inout WeightedReadings) {
        let n = keys.count
        guard keys.contains(where: { "aeiouv".utf8.contains($0) }) else { return }
        // Exact words keep their order. For rare readings only, allow a
        // much more frequent alternative after the existing readings.
        if let exact = full.first(where: { $0.match == .exact }) {
            guard exact.boundaries != 1, exact.frequency < 1_000 else { return }
            // The sentence decoder can put several paths before the first
            // dictionary word. Protect its actual slot in the displayed row.
            let protected = result.prefix(5).lastIndex { item in
                full.contains { $0.match == .exact && $0.text == item.text }
            }.map { $0 + 1 } ?? 1
            guard protected < 5 else { return }
            // Only use spare slots when extending the previous correction
            // policy. Preserve complete readings at both visible cutoffs.
            func hasRoom(for additional: Int = 1) -> Bool {
                (result.count <= 5 - additional || result[5 - additional].consumed < n) &&
                (result.count <= 9 - additional || result[9 - additional].consumed < n)
            }
            let short = n == 4
            if short && !hasRoom() { return }
            let hits = lexicon.corrections(keys[...], history: history, model: languageModel, omissionsOnly: short)
            let floor = max(500, 4 * exact.frequency)
            if let best = hits.first, best.frequency >= floor {
                choices.repair(best, floor: max(3, protected))
            }
            // A missing letter can yield another word. Let a second plausible
            // repair fill a partial slot, never displace a complete reading.
            if hasRoom(for: 2), let best = hits.first,
               let other = hits.dropFirst().first, other.edit == .missing, other.frequency >= floor,
               best.score - other.score < 1.5 {
                choices.repair(other, floor: 4)
            }
            return
        }
        // Keep recognized abbreviations ahead of generic corrections.
        // A short unfinished final syllable is usually intentional as well.
        let alias = full.first.map { $0.match == .short || $0.match == .partial } == true
        let protectsReading = match == .abbreviated || (alias && full.first?.text == result.first?.text)
        if protectsReading && (n < 5 || full.first?.boundaries.nonzeroBitCount == n) { return }

        var parts = 0, weakest = UInt32.max, syllables = 0
        var cursor = 0
        while cursor < n, let step = routes[cursor], let word = step.head, word.match == .exact {
            guard word.frequency < 8_000_000 else { return }
            weakest = min(weakest, word.frequency)
            syllables += word.boundaries.nonzeroBitCount
            parts += 1
            cursor = step.end
        }
        let complete = cursor == n || match == .full
        if complete && parts > 0 && syllables >= 2 * parts { return }
        var corrections = lexicon.corrections(keys[...], history: history, model: languageModel)
        personalModel?.calibrate(&corrections)
        if let first = corrections.first {
            let confident = corrections.count == 1 || first.score - corrections[1].score >= 0.55
            // An extra neighboring key can independently spell an initial.
            // Prefer that mixed spelling unless the preceding text strongly
            // supports its shorter reading. Keep both on the same page.
            if protectsReading, !complete, confident,
               let reading = full.first, result.first?.text == reading.text,
               first.competes(with: reading) {
                let override = first.supported(over: reading, history: history, model: languageModel)
                let fallback = result.dropFirst().first?.consumed == n ? 2 : 1
                choices.repair(first, floor: override ? 0 : fallback)
                return
            }
            let strongEdit = first.edit == .swap || first.edit == .repeated
            let fragmented = syllables > first.text.utf8.count / 3 && parts >= 3
            let accidental = strongEdit && (weakest < 6_000 || fragmented) && first.frequency >= 1_000
                || fragmented && first.score > 9 && weakest < 12_000
            // Swapping the first two letters of e.g. "jianpan" leaves a
            // literal i followed by valid syllables. Preserve raw input and
            // deletion behavior, but offer an unambiguous repair first.
            let swappedInitial = first.edit == .swap && first.offset == 0 && n >= 5 && first.score >= 8
            let usual = (!complete || accidental) && (match != .literalPrefix || swappedInitial)
                && first.score >= (strongEdit ? 6.6 : 7.1)
            let promote = confident && !protectsReading && (usual || (full.isEmpty &&
                first.repairsOmission(against: result.first, complete: complete, literal: match == .literalPrefix,
                                      history: history, model: languageModel)))
            choices.repair(first, floor: promote ? 0 : protectsReading || complete ? 2 : 1,
                           threshold: usual ? (strongEdit ? 6.6 : 7.1) : 5)
            // When the best repair is already a selectable prefix, keep its
            // consumed length and don't push it off the row with a weaker hit.
            if corrections.count > 1 && !protectsReading,
               !result.prefix(5).contains(where: { $0.consumed < n && $0.text == first.text }) {
                choices.repair(corrections[1], floor: 4)
            }
            return
        }

        // Restrict sentence repair to one span bounded by exact words.
        // A single pass over the current best path bounds the extra work.
        guard !protectsReading, match != .literalPrefix, n >= 7 else { return }
        var start = 0
        var prefix = ""
        for _ in 0..<min(parts, 3) {
            guard let route = routes[start], let word = route.head, n - route.end >= 4 else { break }
            start = route.end
            prefix += word.text
            if let tail = routes[start], tail.end == n, tail.head?.match == .exact { continue }
            let hits = lexicon.corrections(keys[start...], history: AssociationModel.history(prefix), model: languageModel)
            repairSpan(hits, prefix: prefix, suffix: "", complete: complete, choices: &choices)
        }
        // Also recognize a mistyped first word followed by an intact ending.
        // Prefer a multi-syllable ending to a single ambiguous last character.
        var probes = 0
        for split in max(4, n - 12)..<n {
            guard let tail = routes[split], tail.end == n, let word = tail.head,
                  word.match == .exact, word.frequency < 8_000_000 else { continue }
            if probes >= 2 { break }
            probes += 1
            let hits = lexicon.corrections(keys[..<split], history: history, model: languageModel)
            repairSpan(hits, prefix: "", suffix: tail.text, complete: complete, choices: &choices)
        }
    }

    private func repairSpan(_ hits: [Lexicon.Correction], prefix: String, suffix: String,
                            complete: Bool, choices: inout WeightedReadings) {
        guard let first = hits.first, first.score >= 8 else { return }
        let strong = first.edit == .swap || first.edit == .repeated
        if complete && !strong { return }
        let threshold = strong ? 9.0 : 10.0
        let confident = hits.count == 1 || first.score - hits[1].score > 1
        choices.repair(first, floor: confident && first.score >= threshold ? 0 : 2,
                       threshold: threshold, prefix: prefix, suffix: suffix)
    }
}

extension PinyinEngine: CandidateRefining {
    public func refine(_ conversion: Conversion, tone: Int, category: CandidateCategory) -> Conversion {
        if tone == 0 && category == .frequency { return conversion }
        if category == .emoji {
            return Conversion(markedText: conversion.markedText, candidates: EmojiIndex.shared?.browse(conversion) ?? [])
        }
        guard let catalog else { return Conversion(markedText: conversion.markedText, candidates: []) }
        let words = catalog.filtered(conversion.candidates, tone: tone, spelling: conversion.markedText)
        let refined = Conversion(markedText: catalog.markedText(conversion.markedText, tone: tone),
                                 candidates: catalog.refined(words, by: category, spelling: conversion.markedText))
        return category == .structure ? candidatePreferences.filtering(refined) : refined
    }

    public func annotation(for candidate: Candidate, category: CandidateCategory) -> String? {
        guard category == .structure else { return nil }
        return catalog?.structure(of: candidate.text)
    }
}
