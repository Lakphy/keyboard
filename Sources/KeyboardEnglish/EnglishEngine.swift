import Foundation
import KeyboardCore

/// An optional local supplement. Build once off the input thread. Only
/// consider a bounded slice of the sorted dictionary for longer prefixes.
public struct EnglishDictionary: Sendable {
    private let words: [String]

    public init(contentsOf url: URL) throws {
        let text = try String(contentsOf: url, encoding: .utf8)
        words = text.split(separator: "\n").compactMap { word in
            guard (5...40).contains(word.utf8.count),
                  word.utf8.allSatisfy({ (97...122).contains($0) }) else { return nil }
            return String(word)
        }.sorted()
    }

    fileprivate func matches(_ prefix: String) -> [String] {
        guard prefix.utf8.count >= 4 else { return [] }
        var low = 0, high = words.count
        while low < high {
            let mid = (low + high) / 2
            if words[mid] < prefix { low = mid + 1 } else { high = mid }
        }
        return words[low...].prefix(96).prefix { $0.hasPrefix(prefix) }
            .sorted { $0.utf8.count < $1.utf8.count }
    }
}

/// Prefix completion is independent of Pinyin ranking and learning. Keep
/// the typed form in slot one, including for unknown names and acronyms.
public final class EnglishEngine: ConversionEngine {
    public let language = "en"
    public let isWordCompletion = true
    public var dictionary: EnglishDictionary?
    private struct Entry {
        let text: String
        let folded: String
        let preservesCase: Bool
    }
    private var frequent: [String: [Entry]] = [:]
    private var exactWords: [String: String] = [:]
    private static let limit = 30

    public init(vocabulary: String) {
        for token in vocabulary.split(whereSeparator: \.isWhitespace) {
            let word = String(token)
            let key = word.lowercased()
            guard exactWords[key] == nil else { continue }
            exactWords[key] = word
            let entry = Entry(text: word, folded: key, preservesCase: word.contains(where: \.isUppercase))
            for length in 1...min(3, key.count) {
                frequent[String(key.prefix(length)), default: []].append(entry)
            }
        }
    }

    /// Only join a pending lowercase spelling to a capital when the case
    /// matches an actual name (e.g. iP or macO). Leave other Pinyin alone.
    public func recognizesMixedCase(_ spelling: String) -> Bool {
        let key = spelling.prefix(3).lowercased()
        return frequent[key]?.contains { $0.text.hasPrefix(spelling) } == true
    }

    public func accepts(_ c: Character, after input: String) -> Bool {
        c.isASCII && (c.isLetter || (c == "'" && !input.isEmpty && input.last != "'"))
    }

    public func convert(_ input: String) -> Conversion {
        guard !input.isEmpty else { return Conversion(markedText: "", candidates: []) }
        let count = input.count
        let prefix = input.lowercased()
        let capitals = count > 1 && input == input.uppercased()
        var result = [Candidate(input, consumed: count)]
        var seen: Set<String> = [input]
        func append(_ word: String, preservesCase: Bool) {
            let text: String
            if capitals {
                text = word.uppercased()
            } else if preservesCase {
                // Preserve the conventional spelling of brands like macOS.
                text = word
            } else {
                text = input + word.dropFirst(count)
            }
            if seen.insert(text).inserted {
                result.append(Candidate(text, consumed: count))
            }
        }
        if let words = frequent[String(prefix.prefix(3))] {
            for word in words where word.folded.hasPrefix(prefix) {
                append(word.text, preservesCase: word.preservesCase)
                if result.count == Self.limit { break }
            }
        }
        if result.count < Self.limit, let dictionary {
            for word in dictionary.matches(prefix) {
                append(word, preservesCase: false)
                if result.count == Self.limit { break }
            }
        }
        return Conversion(markedText: input, candidates: result)
    }
}

extension EnglishEngine: CandidateMixing {
    public func mixing(input: String, primary: Conversion) -> Conversion {
        let count = input.utf8.count
        guard count >= 2,
              count > 2 || primary.candidates.isEmpty || primary.match == .stroke || primary.match == .literalPrefix,
              input.utf8.allSatisfy({ (97...122).contains($0) }) else { return primary }

        // The Shift path always offers the literal spelling. Here only
        // real vocabulary hits qualify, and an exact word outranks a prefix.
        // A late exact match must win even if two earlier completions were
        // already found. Preserve the original byte-length check for names
        // whose Unicode case mapping changes their encoded size.
        let exact = exactWords[input].flatMap { $0.utf8.count == count ? $0 : nil }
        let completionCount = switch primary.match {
        case .stroke, .full: 0
        case .preferred: exact == nil ? 1 : 0
        case .abbreviated, .partial: 1
        case .fallback, .literalPrefix: exact == nil ? 2 : 1
        }
        var first: String?
        var second: String?
        if completionCount > 0, let words = frequent[count <= 3 ? input : String(input.prefix(3))] {
            for word in words where word.text.utf8.count != count && (count <= 3 || word.folded.hasPrefix(input)) {
                if first == nil {
                    first = word.text
                    if completionCount == 1 { break }
                } else {
                    second = word.text
                    break
                }
            }
        }

        let protected: Int
        var additions: [String]
        switch primary.match {
        case .stroke:
            // An English word like "us" may also be a short stroke code.
            // Preserve all the stroke choices and never guess from a prefix.
            guard let exact else { return primary }
            protected = exact == input ? 0 : 3
            additions = [exact]
        case .preferred:
            // Learning a Chinese choice must not remove English altogether.
            guard let hit = exact ?? first else { return primary }
            protected = 9
            additions = [hit]
        case .full:
            // Keep the entire numeric row of an exact reading (you, women,
            // like). An English homograph remains available in the grid.
            guard let exact else { return primary }
            protected = 9
            additions = [exact]
        case .abbreviated, .partial:
            // A genuine abbreviation like hel → 合理 should still win.
            guard let hit = exact ?? first else { return primary }
            protected = 3
            additions = [hit]
            if exact != nil, let first { additions.append(first) }
        case .fallback, .literalPrefix:
            if count == 2 && primary.match == .literalPrefix && exact == nil { return primary }
            if let hit = exact ?? first {
                protected = 0
                additions = [hit]
                if let next = exact == nil ? second : first { additions.append(next) }
            } else {
                // The system dictionary is unranked, even for exact hits.
                // Never promote it over an existing phonetic choice.
                guard count >= 5, let hit = dictionary?.matches(input).first else { return primary }
                protected = 3
                additions = [hit]
            }
        }

        var words = primary.candidates
        // The phonetic dictionary also knows some technology names. Keep
        // only one copy and never displace an already protected choice.
        let index = min(protected, words.count)
        additions.removeAll { hit in
            guard let id = words.prefix(index).firstIndex(where: { $0.text == hit }) else { return false }
            // Built-in brand names (swift → Swift) can be present in both
            // dictionaries. Preserve their slot without learning them twice.
            if primary.match != .preferred && words[id].consumed == count {
                words[id] = Candidate(hit, consumed: count, isSupplementary: true)
            }
            return true
        }
        if additions.isEmpty {
            return Conversion(markedText: primary.markedText, candidates: words, match: primary.match)
        }
        words.removeAll { candidate in
            guard let byte = candidate.text.utf8.first, byte < 128 else { return false }
            return additions.contains(candidate.text)
        }
        let extra = additions.map { Candidate($0, consumed: count, isSupplementary: true) }
        if index == 0, !words.isEmpty {
            // An English head such as "coffee" can win over a literal path.
            // Keep its promoted Emoji next to it, ahead of word completions.
            let symbols = words.dropFirst().prefix(2).prefix {
                $0.isSupplementary && $0.text.unicodeScalars.first?.properties.isEmoji == true
            }
            words.removeSubrange(1..<(1 + symbols.count))
            words.insert(contentsOf: [extra[0]] + symbols + extra.dropFirst(), at: 0)
        } else {
            words.insert(contentsOf: extra, at: index)
        }
        return Conversion(markedText: index == 0 ? input : primary.markedText,
                          candidates: words, match: primary.match)
    }
}
