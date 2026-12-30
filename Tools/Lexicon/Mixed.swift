// Run with make check-mixed. Compare the same Pinyin conversion with and
// without English suggestions, including how much of the spelling is consumed.
import Foundation
import KeyboardCore
import KeyboardEnglish
import KeyboardPinyin

struct Audit {
    let protected: Int
    private(set) var seen = Set<String>()
    private(set) var first = 0, marked = 0, positions = 0, invalid = 0
    private(set) var sourceOnly = 0

    init(protected: Int) { self.protected = protected }

    mutating func compare(_ key: String, pinyin: PinyinEngine, english: EnglishEngine) {
        guard seen.insert(key).inserted else { return }
        let a = pinyin.convert(key)
        let b = english.mixing(input: key, primary: a)
        let head = a.candidates.first, mixed = b.candidates.first
        let changed = head?.text != mixed?.text || head?.consumed != mixed?.consumed
        if changed { first += 1 }
        else if head != mixed { sourceOnly += 1 }
        let edited = a.markedText != b.markedText
        if edited { marked += 1 }
        let shifted = a.candidates.prefix(protected).indices.contains { i in
            let old = a.candidates[i]
            guard b.candidates.indices.contains(i) else { return true }
            let new = b.candidates[i]
            return old.text != new.text || old.consumed != new.consumed
        }
        if shifted { positions += 1 }
        let bad = b.candidates.contains { $0.text.isEmpty || !(1...key.utf8.count).contains($0.consumed) }
        if bad { invalid += 1 }
        if (changed || edited || shifted || bad), first + marked + positions + invalid <= 20 {
            print(key, a.markedText, a.candidates.prefix(protected).map(\.text),
                  "→", b.markedText, b.candidates.prefix(protected).map(\.text))
        }
    }

    var passed: Bool { !seen.isEmpty && first + marked + positions + invalid == 0 }

    func report(_ name: String) {
        print("\(name) 共 \(seen.count) 组，首选变化 \(first)，预编辑变化 \(marked)，前 \(protected) 个已有候选位移 \(positions)，无效候选 \(invalid)，仅首选来源标记变化 \(sourceOnly)")
    }
}

let pinyin = try PinyinEngine(lexicon: Lexicon(url: URL(filePath: "build/pinyin.kbd")))
pinyin.languageModel = try AssociationModel(url: URL(filePath: "build/contexts.kbl"))
let strokeFile = URL(filePath: "Data/strokes.tsv")
let strokes = try StrokeIndex(url: strokeFile)
pinyin.strokes = strokes
let vocabulary = try String(contentsOfFile: "Data/english.txt", encoding: .utf8)
let english = EnglishEngine(vocabulary: vocabulary)
english.dictionary = try? EnglishDictionary(contentsOf: URL(filePath: "/usr/share/dict/words"))
let lines = try String(contentsOfFile: "build/dictionary.tsv", encoding: .utf8).split(separator: "\n")
var complete = Audit(protected: 9), initials = Audit(protected: 3)
var mixed = Audit(protected: 3), prefixes = Audit(protected: 3)
var alternateSpellings = Set<String>()

for (index, line) in lines.lazy.filter({ !$0.hasPrefix("#") }).enumerated() {
    let parts = line.prefix { $0 != "\t" }.split(separator: " ")
    let key = parts.joined()
    guard !key.isEmpty else { continue }
    complete.compare(key, pinyin: pinyin, english: english)
    // Derive aliases from the dictionary's syllables independently of the
    // runtime normalizer. Compare every candidate, including consumed lengths.
    if parts.contains(where: { $0.hasPrefix("ju") || $0.hasPrefix("qu") || $0.hasPrefix("xu") }) {
        let alternate = parts.map { part in
            if part.hasPrefix("ju") || part.hasPrefix("qu") || part.hasPrefix("xu") {
                return String(part.prefix(1)) + "v" + part.dropFirst(2)
            }
            return String(part)
        }.joined()
        if alternateSpellings.insert(alternate).inserted {
            let expected = pinyin.convert(key)
            let actual = pinyin.convert(alternate)
            guard !actual.candidates.isEmpty, actual.candidates == expected.candidates,
                  actual.markedText.filter({ $0 != " " }) == alternate else {
                print("拼写别名不一致：\(alternate) / \(key)")
                exit(1)
            }
        }
    }
    // Sample the intermediate spellings separately from full readings.
    guard index < 24_000, parts.count > 1, let first = parts.first, let last = parts.last else { continue }
    let short = parts.map { $0.prefix(1) }
    let alias = short.joined()
    if alias.count >= 3 { initials.compare(alias, pinyin: pinyin, english: english) }
    for code in [String(first) + short.dropFirst().joined(), short.dropLast().joined() + String(last)] where code.count >= 3 {
        mixed.compare(String(code), pinyin: pinyin, english: english)
    }
    if key.count > 3 {
        for end in 3..<key.count { prefixes.compare(String(key.prefix(end)), pinyin: pinyin, english: english) }
    }
}
complete.report("全拼和英文直打")
initials.report("简拼")
mixed.report("混拼")
prefixes.report("全拼前缀")
print("j/q/x 后用 v 代替 u 共 \(alternateSpellings.count) 组，候选和消耗长度一致")
let words = vocabulary.split(whereSeparator: \.isWhitespace)
let found = words.filter { word in
    let key = word.lowercased()
    return english.mixing(input: key, primary: pinyin.convert(key)).candidates.prefix(9).contains {
        $0.consumed == key.utf8.count && $0.text.lowercased() == key
    }
}
print("常用英文词小写输入后前九命中 \(found.count)/\(words.count)，忽略大小写")
guard complete.passed && initials.passed && mixed.passed && prefixes.passed && !alternateSpellings.isEmpty else { exit(1) }

// The alternate spellings of one character must not crowd another
// complete stroke code out of the bounded candidate list.
let strokeKeys = Array("xhspnz")
var strokeCount = 0
var encoded = Set<String>()
for row in try String(contentsOf: strokeFile, encoding: .utf8).split(whereSeparator: \.isNewline)
    where !row.hasPrefix("#") {
    let fields = row.split(separator: "\t")
    let code = "u" + String(fields[0].map { strokeKeys[$0.wholeNumberValue!] })
    let word = String(fields[1])
    guard let result = strokes.convert(code), result.match == .stroke,
          result.markedText.count == code.count,
          result.candidates.contains(Candidate(word, consumed: code.count)) else {
        print("笔画输入缺失", code, word)
        exit(1)
    }
    encoded.insert(word)
    strokeCount += 1
}
let catalog = try String(contentsOfFile: "Data/characters.tsv", encoding: .utf8)
let expected = Set(catalog.split(whereSeparator: \.isNewline).map { String($0.prefix(1)) })
guard !encoded.isEmpty, encoded == expected else {
    print("笔顺表与汉字表覆盖范围不一致")
    exit(1)
}
print("笔顺核验通过，共 \(encoded.count) 字、\(strokeCount) 组编码")

// Exercise the actual decoder, not only the compiled search keys. An alias
// may compete with a Pinyin homophone or a long list of chat suggestions.
let emojiSource = try String(contentsOfFile: "Data/Emoji/unicode.tsv", encoding: .utf8)
let sequences = emojiSource.split(separator: "\n")
guard sequences.count == 3972, PinyinEngine.hasEmojiData else {
    print("Emoji 资源不完整")
    exit(1)
}
let search = try PinyinEngine(lexicon: Lexicon(url: URL(filePath: "build/pinyin.kbd")))
search.languageModel = pinyin.languageModel
search.strokes = strokes
_ = search.loadContextModel(in: URL(filePath: "build"))
for (column, label) in [(6, "中文名全拼"), (3, "规范化英文名")] {
    var first = 0
    for line in sequences {
        let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
        let input = fields[column].prefix { $0 != "|" }.lowercased().filter { $0.isLetter || $0.isNumber }
        let spelling = search.convert(input)
        let tab = search.refine(Conversion(markedText: input, candidates: spelling.candidates, match: spelling.match),
                                tone: 0, category: .emoji)
        guard tab.candidates.count == sequences.count,
              let hit = tab.candidates.prefix(9).firstIndex(where: { $0.text.utf8.elementsEqual(fields[0].utf8) }),
              tab.candidates[hit].consumed == input.count else {
            print("Emoji 前九项缺少", fields[0], label, input)
            exit(1)
        }
        if hit == 0 { first += 1 }
    }
    print("Emoji \(label)共 \(sequences.count) 项，首位 \(first)，全部命中前九项")
}
