import KeyboardCore

/// One column per end offset, one lexical edge per start. A common prefix
/// survives appends, middle edits and backspace. Never cache a final edge:
/// partial syllables and standalone aliases are valid only at end-of-input.
/// Recheck backwards lookahead on each edit. A forward beam may survive
/// only if its entire incoming frontier and local scoring inputs still agree.
final class SpellingGraph {
    private struct Column {
        var prefix: [Word]?
        var heads: [Word?]
        var known: UInt64 = 0
        var transition: Transition?
    }
    private struct Transition {
        var key: SentenceDecoder.Anchor
        var paths: [SentenceDecoder.Hypothesis]
    }
    let longContext = ContextWorkspace()
    private var columns = [Column]()
    private var spelling = [UInt8]()
    private var context = ""
    private var revision: UInt64 = 0
    private var links: [UInt64: Double]?
    private(set) var reused = 0
    private(set) var reusedPaths = 0
    private var pathContext = ""
    private var pathRevision: UInt64 = 0

    func beginSentence(after preceding: String, version: UInt64) {
        if pathRevision == version, pathContext.utf8.elementsEqual(preceding.utf8) { return }
        pathContext = preceding
        pathRevision = version
        for index in columns.indices { columns[index].transition = nil }
    }

    // At most one frontier per end offset, automatically discarded with
    // that column when the input diverges. Arrays share immutable storage.
    func paths(endingAt end: Int, key: SentenceDecoder.Anchor) -> [SentenceDecoder.Hypothesis]? {
        guard end <= columns.count, let hit = columns[end - 1].transition, hit.key == key else { return nil }
        reusedPaths += hit.paths.count
        return hit.paths
    }

    func save(_ paths: [SentenceDecoder.Hypothesis], endingAt end: Int, key: SentenceDecoder.Anchor) {
        guard end <= columns.count, !paths.isEmpty else { return }
        columns[end - 1].transition = Transition(key: key, paths: paths)
    }

    // Topic and collocation retrieval depends on the confirmed prefix, not
    // on which initials follow it. Never cache choices or user preferences.
    func evidence(after prefix: String, model: AssociationModel, version: UInt64) -> [UInt64: Double] {
        if revision == version, context == prefix, let links { return links }
        context = prefix
        revision = version
        let result = model.abbreviationEvidence(after: prefix)
        links = result
        return result
    }

    func reset(keepContext: Bool = false) {
        if !keepContext { longContext.reset() }
        spelling = []
        context = ""
        pathContext = ""
        links = nil
        columns = []
        reused = 0
        reusedPaths = 0
    }

    func update(_ keys: [UInt8]) {
        let limit = min(spelling.count, keys.count)
        var common = 0
        while common < limit && spelling[common] == keys[common] { common += 1 }
        if columns.count > common { columns.removeLast(columns.count - common) }
        spelling = keys
        reused = 0
        reusedPaths = 0
    }

    func lookup(_ key: ArraySlice<UInt8>, hash: UInt64, using read: Lexicon.Lookup,
                words: inout [Word]) -> Word? {
        let start = key.startIndex, end = key.endIndex
        while columns.count < end {
            columns.append(Column(heads: Array(repeating: nil, count: columns.count + 1)))
        }
        let index = end - 1
        let bit = UInt64(1) << start
        if columns[index].known & bit != 0 {
            reused += 1
            if start == 0 { words = columns[index].prefix ?? [] }
            return columns[index].heads[start]
        }
        let head = read(key, hash, 0, start == 0 ? 320 : 1, false, start == 0, &words)
        if start == 0 { columns[index].prefix = words }
        columns[index].heads[start] = head
        columns[index].known |= bit
        return head
    }
}

extension PinyinEngine: IncrementalConversionEngine {
    public func makeIncrementalConverter() -> any IncrementalConverter {
        SpellingSession(engine: self)
    }
}

final class SpellingSession: ContextualIncrementalConverter {
    let graph = SpellingGraph()
    private let engine: PinyinEngine
    init(engine: PinyinEngine) { self.engine = engine }

    func convert(_ input: String, preceding: String, afterDeletion: Bool) -> Conversion {
        engine.convert(input, preferComplete: afterDeletion, preceding: preceding, graph: graph)
    }

    func reset() { graph.reset() }
    func resetSpelling() { graph.reset(keepContext: true) }

    func predictions(after context: String, limit: Int) -> [String] {
        engine.predictions(after: context, limit: limit, workspace: graph.longContext)
    }
}
