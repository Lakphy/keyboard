/// The consumed prefix belongs to the raw input, never to the displayed text.
/// This also lets an engine return a whole sentence and shorter alternatives.
public struct Candidate: Equatable, Sendable {
    public let text: String
    public let consumed: Int
    /// Supplied by a second dictionary, never learned as a phonetic choice.
    public let isSupplementary: Bool
    /// Positive evidence only. A composed sentence, dictionary stem or other
    /// engine's candidate need not have a single verified reading.
    public enum Reading: Sendable { case unspecified, exact, abbreviated, correction }
    public let reading: Reading
    public var isCorrection: Bool { reading == .correction }
    public var isExactReading: Bool { reading == .exact }

    public init(_ text: String, consumed: Int, isSupplementary: Bool = false, reading: Reading = .unspecified) {
        self.text = text
        self.consumed = consumed
        self.isSupplementary = isSupplementary
        self.reading = reading
    }

    // Provenance is a ranking hint. The same selectable item may be reached
    // both through an exact spelling and through the spelling graph.
    public static func == (lhs: Candidate, rhs: Candidate) -> Bool {
        lhs.consumed == rhs.consumed && lhs.isSupplementary == rhs.isSupplementary && lhs.text == rhs.text
    }
}

public struct Conversion: Sendable {
    /// Evidence about the leading reading, before another language is mixed in.
    public enum Match: Sendable {
        case preferred, full, abbreviated, partial, fallback, literalPrefix, stroke
    }
    public let match: Match
    /// The decoder has already applied an explicit or learned preference.
    /// Editing and non-phonetic modes also keep their original order.
    public let protectsFirst: Bool
    public let markedText: String
    public let candidates: [Candidate]
    public init(markedText: String, candidates: [Candidate], match: Match = .fallback,
                protectsFirst: Bool? = nil) {
        self.match = match
        self.markedText = markedText
        self.candidates = candidates
        self.protectsFirst = match == .stroke || match == .literalPrefix || (protectsFirst ?? (match == .preferred))
    }
}

/// Ranks a second vocabulary only for a complete, unfiltered spelling.
public protocol CandidateMixing: AnyObject {
    func mixing(input: String, primary: Conversion) -> Conversion
}

/// The caller describes how the current segment was reached. Engines that
/// do not use these hints continue to implement only convert(_:).
public enum ConversionContext: Sendable { case afterNumber, afterDeletion }

/// Some punctuation is ambiguous until the next key (e.g. a domain name).
public enum SpellingSymbol: Sendable { case period, literal }

public protocol ConversionEngine: AnyObject {
    var language: String { get }
    var isWordCompletion: Bool { get }
    func accepts(_ character: Character, after input: String) -> Bool
    func convert(_ input: String) -> Conversion
    func convert(_ input: String, context: ConversionContext) -> Conversion
    func recordSelection(input: String, text: String)
    func punctuation(_ character: Character) -> String?
    func spellingSymbol(_ character: Character) -> SpellingSymbol?
}

public extension ConversionEngine {
    var isWordCompletion: Bool { false }
    func convert(_ input: String, context: ConversionContext) -> Conversion { convert(input) }
    func recordSelection(input: String, text: String) {}
    func punctuation(_ character: Character) -> String? { nil }
    func spellingSymbol(_ character: Character) -> SpellingSymbol? { nil }
}

/// The client owns the history. A shared engine must never remember another
/// client's surrounding text or request text from the host application.
public protocol ContextualConversionEngine: ConversionEngine {
    func convert(_ input: String, preceding: String, afterDeletion: Bool) -> Conversion
    func predictions(after context: String, limit: Int) -> [String]
}

/// Optional per-composition workspace. A shared engine must never cache the
/// active spelling, caret or contextual ranking for another text client.
public protocol IncrementalConverter: AnyObject {
    func convert(_ input: String, preceding: String, afterDeletion: Bool) -> Conversion
    func reset()
}

/// Separate the short-lived spelling graph from a client's confirmed context.
/// A full reset must still drop both, including any cached hidden states.
public protocol ContextualIncrementalConverter: IncrementalConverter {
    func resetSpelling()
    func predictions(after context: String, limit: Int) -> [String]
}

public protocol IncrementalConversionEngine: ContextualConversionEngine {
    func makeIncrementalConverter() -> any IncrementalConverter
}

/// Candidate ordering is shared by keyboard commands and the expanded panel.
public enum CandidateCategory: Int, CaseIterable, Sendable {
    case frequency, radical, strokes, emoji, structure
}

/// Languages can opt into tone filtering and additional candidate groupings.
public protocol CandidateRefining: ConversionEngine {
    func refine(_ conversion: Conversion, tone: Int, category: CandidateCategory) -> Conversion
    func annotation(for candidate: Candidate, category: CandidateCategory) -> String?
}
