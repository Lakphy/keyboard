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
    private let lexicon: Lexicon
    public var languageModel: AssociationModel?

    public var continuationMemory: ContinuationMemory?

    public func predictions(after context: String, limit: Int) -> [String] {
        guard limit > 0 else { return [] }
        let history = AssociationModel.history(context)
        guard history != 0 else { return [] }
        let count = min(limit, 9)
        let local = learningEnabled ? continuationMemory : nil
        let baseline = languageModel?.predictions(
            history, after: context, limit: local == nil ? count : 9, recent: local?.recentWords()
        ) ?? []
        return local?.predictions(after: context, baseline: baseline, limit: count) ?? baseline
    }

    /// Only call after the client has confirmed an adjacent Chinese commit.
    public func recordContinuation(after context: String, text: String) {
        guard learningEnabled, !context.isEmpty, AssociationModel.history(context) != 0 else { return }
        continuationMemory?.record(after: context, text: text)
    }

    public func convert(_ input: String, preceding: String, afterDeletion: Bool) -> Conversion {
        convert(input, preferComplete: afterDeletion, preceding: preceding)
    }

    public var personal = PersonalDictionary()
    public var learningEnabled = false
    public var correctionEnabled = true
    public var catalog: CharacterCatalog?
    public var strokes: StrokeIndex?
    private let learning: LearningStore?

    public init(lexicon: Lexicon, learning: LearningStore? = nil) {
        self.lexicon = lexicon
        self.learning = learning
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
        if learningEnabled { learning?.record(input: input, text: text) }
    }

    // Offer symbols only as alternatives to a matching word. They never
    // participate in the sentence path or replace Hanzi automatically.
    private static let emoji = [
        "你好": "👋", "计算机": "💻", "电脑": "💻", "手机": "📱", "键盘": "⌨️",
        "相机": "📷", "鼠标": "🖱️", "电话": "☎️", "邮件": "📧", "文件夹": "📁",
        "钱": "💰", "礼花": "🎉", "水": "💧", "火": "🔥", "树": "🌳", "桃子": "🍑",
        "开心": "😁", "哈哈": "😄", "笑": "😂", "微笑": "😊", "哭": "😭",
        "难过": "😢", "生气": "😠", "惊讶": "😮", "再见": "👋", "谢谢": "🙏",
        "赞": "👍", "好": "👌", "好的": "👌", "加油": "💪", "鼓掌": "👏", "握手": "🤝",
        "喜欢": "🥰", "爱心": "❤️", "玫瑰": "🌹", "礼物": "🎁", "蛋糕": "🎂",
        "生日快乐": "🎂", "庆祝": "🎉", "新年快乐": "🧧", "晚安": "🌙", "早安": "🌞",
        "太阳": "☀️", "星星": "⭐️", "月亮": "🌙", "彩虹": "🌈", "下雨": "🌧️",
        "苹果": "🍎", "西瓜": "🍉", "咖啡": "☕️", "啤酒": "🍺", "奶茶": "🧋",
        "十": "🔟", "石": "🪨", "猫": "🐱", "狗": "🐶", "熊猫": "🐼", "火箭": "🚀", "飞机": "✈️"
    ]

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

    // Lower-confidence associations belong only in the explicit emoji tab.
    private static let categoryEmoji = [
        "书": "📖", "书本": "📚", "读书": "📖", "看书": "📖", "学习": "📚",
        "笔": "🖊️", "写": "✍️", "写字": "✍️", "纸": "📄", "信": "✉️", "报纸": "📰",
        "食": "🍽️", "吃": "🍽️", "吃饭": "🍚", "饭": "🍚", "米饭": "🍚", "匙": "🥄",
        "勺子": "🥄", "筷子": "🥢", "面条": "🍜", "面包": "🍞", "饺子": "🥟", "茶": "🍵",
        "牛奶": "🥛", "葡萄": "🍇", "橙子": "🍊", "香蕉": "🍌", "草莓": "🍓", "鱼": "🐟",
        "鸟": "🐦", "狮": "🦁", "狮子": "🦁", "兔子": "🐰", "花": "🌸", "草": "🌱",
        "山": "⛰️", "海": "🌊", "云": "☁️", "雨": "🌧️", "雪": "❄️", "闪电": "⚡",
        "家": "🏠", "学校": "🏫", "公司": "🏢", "医院": "🏥", "银行": "🏦", "车": "🚗",
        "汽车": "🚗", "火车": "🚆", "地铁": "🚇", "自行车": "🚲", "走": "🚶", "跑步": "🏃",
        "游泳": "🏊", "唱歌": "🎤", "音乐": "🎵", "电影": "🎬", "拍照": "📷", "睡觉": "😴",
        "想": "🤔", "看": "👀", "听": "👂", "说": "🗣️", "爱": "❤️", "拥抱": "🤗",
        "手": "✋", "心": "❤️", "时间": "⏰", "日历": "📅", "钥匙": "🔑", "锁": "🔒"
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

    private struct Route {
        var cost: Double
        var text: String
        var mask: UInt64
        var end: Int
        var head: Word?
    }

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

    private func convert(_ input: String, preferComplete: Bool, preceding: String = "",
                         retryAfterDeletion: Bool = false) -> Conversion {
        let history = AssociationModel.history(preceding)
        let empty = Conversion(markedText: input, candidates: [])
        guard !input.isEmpty, input.utf8.count <= 127 else { return empty }
        if input.utf8.first == UInt8(ascii: "u"), let strokes {
            let custom = !personal.entries.isEmpty &&
                personal.entries[input.utf8.reduce(Lexicon.seed, Lexicon.step)]?.contains { $0.spelling == input } == true
            if !custom, let result = strokes.convert(input) { return result }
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
                for i in start..<n {
                    hash = Lexicon.step(hash, keys[i])
                    if literalShortcuts { typedHash = Lexicon.step(typedHash, typed[i]) }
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
                        selected = lookup(key, hash, mask, limit, final, start == 0 && end < n, &matches)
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
                    let cost = next.cost + 19 - log(Double(max(1, primary.frequency))) + penalty - suffixBonus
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
        let learned = learningEnabled ? learning?.preferred(for: input) : nil
        if let learned { add(learned, n) }
        func addNamedSymbols(_ text: String) {
            if let symbols = Self.namedSymbols[text] {
                for symbol in symbols { add(symbol, n) }
            }
        }
        var rescored: [Hypothesis] = []
        var initials = [String]()
        var secondaryInitials = [String]()
        if !personalized, learned == nil, let model = languageModel, !edges.isEmpty,
           let best = routes[0], let head = best.head, best.end < n || history != 0 {
            if history != 0, (2...5).contains(n) {
                let exact = full.contains { $0.match == .exact }
                let pure = best.end == n && head.match == .short
                    && head.boundaries.nonzeroBitCount == n && head.text.utf8.count == n * 3
                // "sh", "ch" and "zh" can also be the beginnings of single
                // syllables. A strong word competes only before any deletion.
                let retroflex = n == 2 && keys[1] == 104 && [99, 115, 122].contains(keys[0])
                if !exact && pure {
                    initials = lexicon.rankInitials(keys, words: full, after: preceding, history: history, model: model)
                } else if !preferComplete, model.initials != nil, n <= 4, keys == typed,
                          head.text.utf8.first.map({ $0 >= 128 }) == true {
                    if !exact && (retroflex || (n >= 3 && head.match != .exact)) {
                        let list = lexicon.rankInitials(keys, words: full, after: preceding, history: history,
                                                       model: model, requireSupport: true)
                        if retroflex { initials = Array(list.prefix(3)) }
                        else { secondaryInitials = Array(list.prefix(2)) }
                    } else if exact && n == 2 && head.boundaries == 1 {
                        // An exact syllable always wins. At most one additional
                        // word can appear when supported by an explicit collocation.
                        secondaryInitials = lexicon.secondaryInitials(keys, after: preceding, history: history,
                                                                     model: model)
                    }
                }
            }
            if let first = initials.first {
                add(first, n)
            } else {
                rescored = decode(model: model, edges: edges, routes: routes, keys: keys, history: history)
                if let best = rescored.first { add(best.text, n) }
            }
        }
        if let best = routes[0] {
            add(best.text, n)
            if best.head?.match == .exact && best.end == n { addNamedSymbols(best.text) }
        }
        if let top = result.first, let symbol = Self.emoji[top.text] { add(symbol, n) }
        for word in initials.dropFirst() { add(word, n) }
        for word in secondaryInitials { add(word, n) }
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
            for item in rescored.dropFirst().prefix(4) where item.cost <= winner.cost + 8 {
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
        let segmentation = (initials.isEmpty ? (rescored.first?.mask ?? routes[0]?.mask ?? 0)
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
            if item.match == .exact, let symbol = Self.emoji[item.text] { add(symbol, n) }
        }
        for (end, words) in shorter.reversed() {
            for item in words where item.match == .exact { add(item.text, end) }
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
        let match: Conversion.Match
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
        if correctionEnabled, !preferComplete, !retryAfterDeletion, forced == 0,
           !personalized, learned == nil, initials.isEmpty, secondaryInitials.isEmpty,
           (4...32).contains(n) {
            addCorrections(to: &result, keys: keys, routes: routes, full: full, match: match, history: history)
        }
        return Conversion(markedText: String(decoding: marked, as: UTF8.self), candidates: result, match: match)
    }
}

private extension PinyinEngine {
    private func addCorrections(to result: inout [Candidate], keys: [UInt8], routes: [Route?], full: [Word],
                                match: Conversion.Match, history: UInt64) {
        let n = keys.count
        guard keys.contains(where: { "aeiouv".utf8.contains($0) }) else { return }
        // Exact words keep their order. For rare readings only, allow a
        // much more frequent alternative after the existing readings.
        if let exact = full.first(where: { $0.match == .exact }) {
            guard n >= 5, exact.boundaries != 1, exact.frequency < 1_000 else { return }
            // The sentence decoder can put several paths before the first
            // dictionary word. Protect its actual slot in the displayed row.
            let protected = result.prefix(5).lastIndex { item in
                full.contains { $0.match == .exact && $0.text == item.text }
            }.map { $0 + 1 } ?? 1
            guard protected < 5 else { return }
            let hits = lexicon.corrections(keys[...], history: history, model: languageModel)
            if let best = hits.first, best.frequency >= max(500, 4 * exact.frequency) {
                insertCorrection(best.text, at: max(3, protected), into: &result, count: n)
            }
            return
        }
        // Never promote a correction over a recognized abbreviated word.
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
        let corrections = lexicon.corrections(keys[...], history: history, model: languageModel)
        if let first = corrections.first {
            let confident = corrections.count == 1 || first.score - corrections[1].score >= 0.55
            let strongEdit = first.edit == .swap || first.edit == .repeated
            let fragmented = syllables > first.text.utf8.count / 3 && parts >= 3
            let accidental = strongEdit && (weakest < 6_000 || fragmented) && first.frequency >= 1_000
                || fragmented && first.score > 9 && weakest < 12_000
            let promote = confident && !protectsReading && (!complete || accidental) && match != .literalPrefix
                && first.score >= (strongEdit ? 6.6 : 7.1)
            insertCorrection(first.text, at: promote ? 0 : protectsReading || complete ? 2 : 1, into: &result, count: n)
            // When the best repair is already a selectable prefix, keep its
            // consumed length and don't push it off the row with a weaker hit.
            if corrections.count > 1 && !protectsReading,
               !result.prefix(5).contains(where: { $0.consumed < n && $0.text == first.text }) {
                insertCorrection(corrections[1].text, at: 4, into: &result, count: n)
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
            if repairSpan(hits, prefix: prefix, suffix: "", complete: complete, into: &result, count: n) { return }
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
            if repairSpan(hits, prefix: "", suffix: tail.text, complete: complete, into: &result, count: n) { return }
        }
    }

    private func repairSpan(_ hits: [Lexicon.Correction], prefix: String, suffix: String,
                            complete: Bool, into result: inout [Candidate], count: Int) -> Bool {
        guard let first = hits.first, first.score >= 8 else { return false }
        let strong = first.edit == .swap || first.edit == .repeated
        if complete && !strong { return false }
        let promote = first.score >= (strong ? 9 : 10) && (hits.count == 1 || first.score - hits[1].score > 1)
        insertCorrection(prefix + first.text + suffix, at: promote ? 0 : 2, into: &result, count: count)
        return true
    }

    private func insertCorrection(_ text: String, at index: Int, into result: inout [Candidate], count: Int) {
        if let existing = result.firstIndex(where: { $0.text == text }) {
            if existing <= index || result[existing].consumed != count { return }
            result.remove(at: existing)
        }
        result.insert(Candidate(text, consumed: count), at: min(index, result.count))
    }
}

extension PinyinEngine: CandidateRefining {
    public func refine(_ conversion: Conversion, tone: Int, category: CandidateCategory) -> Conversion {
        if tone == 0 && category == .frequency { return conversion }
        guard let catalog else { return Conversion(markedText: conversion.markedText, candidates: []) }
        var words = catalog.filtered(conversion.candidates, tone: tone, spelling: conversion.markedText)
        if category == .emoji {
            // Allow a symbol associated with a less frequent homophone to be
            // found without placing every symbol in the normal first row.
            var seen = Set(words.map(\.text))
            let extras = words.compactMap { word -> Candidate? in
                guard let glyph = Self.emoji[word.text] ?? Self.categoryEmoji[word.text],
                      seen.insert(glyph).inserted else { return nil }
                return Candidate(glyph, consumed: word.consumed)
            }
            words.append(contentsOf: extras)
        }
        return Conversion(markedText: catalog.markedText(conversion.markedText, tone: tone),
                          candidates: catalog.refined(words, by: category, spelling: conversion.markedText))
    }

    public func annotation(for candidate: Candidate, category: CandidateCategory) -> String? {
        guard category == .structure else { return nil }
        return catalog?.structure(of: candidate.text)
    }
}

private extension PinyinEngine {
    struct Edge {
        var end: Int
        var cost: Double
        var head: Word
    }

    struct Hypothesis {
        var text: String
        var history: UInt64
        var cost: Double
        var mask: UInt64
        var complete: Bool
    }

    /// A bounded beam over viable segmentations and homophones. Edge costs
    /// are expressed relative to the cheapest suffix at the same byte offset.
    /// Thus a partial path and a longer one can compete on the same scale.
    private func decode(model: AssociationModel, edges: [[Edge]], routes: [Route?],
                        keys: [UInt8], history: UInt64) -> [Hypothesis] {
        let n = keys.count
        let width = n <= 24 ? 8 : 5
        let allowShortAlternates = n > 4
        var beam = [[Hypothesis]](repeating: [], count: n + 1)
        beam[0] = [Hypothesis(text: "", history: history == 0 ? AssociationModel.beginning : history, cost: 0, mask: 0, complete: true)]
        let hints = history != 0 ? model.suggestions(history, limit: 16) : []
        let single = routes[0]?.end == n
        // A run of fully spelled multi-character words has stronger lexical
        // evidence than a sentence assembled from isolated characters.
        var wholeWords = true
        var cursor = 0
        while cursor < n {
            guard let route = routes[cursor], let head = route.head, head.match == .exact,
                  head.boundaries != 1 else { wholeWords = false; break }
            cursor = route.end
        }
        for start in 0..<n where !beam[start].isEmpty {
            guard let route = routes[start], let anchor = route.head else { return [] }
            // Histories are ordered by cost. Keep the beam broad where
            // ambiguous, but avoid scoring unlikely tails at every edge.
            let ceiling = beam[start][0].cost + 6.5
            let viable = edges[start].filter { edge in
                if edge.end == route.end { return true }
                guard !single else { return false }
                if edge.head.match == .partial && edge.head.boundaries == 1 && anchor.match == .short {
                    return edge.cost - route.cost <= 11
                }
                // Keep a strong mixed word intact. An extremely rare abbreviation
                // can instead represent two common words, e.g. xq + bj.
                if anchor.match == .short && anchor.frequency < 30 && edge.head.match == .short {
                    return edge.head.frequency >= 300 && edge.cost - route.cost <= 11
                }
                if anchor.match == .short && anchor.frequency >= 500 &&
                    (edge.end >= route.end || route.mask & (1 << edge.end) == 0) { return false }
                // A frequent complete word should not be broken into unrelated
                // fragments just because an informal corpus likes the suffix.
                if anchor.match == .exact && anchor.frequency >= 4_000 &&
                    anchor.boundaries != 1 && edge.end < route.end &&
                    (anchor.frequency >= 15_000 || route.mask & (1 << edge.end) == 0) { return false }
                return edge.head.match == .exact && edge.cost - route.cost <= 11
            }.sorted { $0.cost < $1.cost }
            // Near the front of the beam use whole-word collocations as
            // extra evidence, including when the leading reading is ambiguous.
            // Never promote an unseen spelling or change the consumed bytes.
            let links = start > 0 && viable.contains(where: { $0.head.boundaries != 1 })
                ? beam[start].prefix(3).map { model.suggestions($0.history, limit: 8, curatedOnly: true) } : []
            for edge in viable.prefix(3) {
                let head = edge.head
                let key = keys[start..<edge.end]
                let stem = head.match == .partial && head.boundaries == 1
                let limit = start == 0 && history != 0 ? 48 : (stem && allowShortAlternates ? 24 : 14)
                let options = lexicon.matches(key, hash: key.reduce(Lexicon.seed, Lexicon.step),
                    boundaries: head.boundaries, limit: limit, isFinal: edge.end == n || stem)
                // A user word anywhere on the preferred path is authoritative.
                guard options.contains(where: { $0.text == head.text && $0.frequency == head.frequency }) else {
                    if edge.end == route.end { return [] }
                    continue
                }
                let delta = edge.cost - route.cost
                let compound = wholeWords && head.match == .exact && head.boundaries != 1
                var intrinsicHead: Double?
                for word in options where word.match == head.match && word.boundaries == head.boundaries {
                    let novel = word.text != head.text
                    // Even two pairs of initials supply a useful context for
                    // the second pair. Never reorder a bare four-letter alias.
                    let shortTail = n == 4 && start > 0 && edge.end == n && head.match == .short
                    if novel && head.match != .exact && history == 0 && !allowShortAlternates && !shortTail { continue }
                    let prior = log(Double(head.frequency) / Double(max(1, word.frequency)))
                    var bonus = 0.0
                    if start == 0, let rank = hints.firstIndex(where: { $0.text == word.text }) {
                        let source = hints[rank].source
                        bonus = (source == 3 ? (word.match == .short ? 15.0 : 8.5) : source == 2 ? 4.7 : source == 1 ? 2.1 : 1.0)
                            / (1 + Double(rank) * 0.09)
                    }
                    if novel && prior > (bonus > 0 ? 10 : 7.5) { continue }
                    let size = word.text.unicodeScalars.count
                    let prefix = size > 4 ? AssociationModel.history(String(word.text.unicodeScalars.prefix(4)))
                        : AssociationModel.history(word.text)
                    let suffix = size > 4 ? AssociationModel.history(word.text) : prefix
                    let strong = size > 1 && head.frequency >= 500
                    // A character's prior is centered on a common frequency
                    // in the training set. Remove the resulting length bias:
                    // splitting one syllable into two must pay for both. Use
                    // the same prior for a phrase and its component readings.
                    let length = min(size, 4)
                    let charPrior = model.prior(prefix, length: length)
                    let background = charPrior * 0.8 - Double(length) * 5.1
                    let lexical: Double
                    if word.match == .short { lexical = 0.45 }
                    else if compound && bonus == 0 { lexical = 0.55 }
                    else { lexical = strong && bonus == 0 ? 0.75 : 0.32 }
                    var cost = delta * 0.31 + prior * lexical - background - bonus
                    // Subtract part of the phrase's context-free likelihood
                    // from its contextual score. This cancels the bias toward
                    // conversational words without suppressing cross-word
                    // evidence. Center on the head so the original path keeps
                    // its cost when compared with a different segmentation.
                    let strongTerm = compound && !single && size == 2 && !novel && word.frequency >= 1000
                    if (compound && options.count > 1) || strongTerm {
                        let cohesion = model.gain(history: 0, next: prefix, length: length)
                        if strongTerm {
                            // A frequent written term may be almost absent
                            // from chat. Compensate only the leading exact
                            // reading in a sequence of full words. The log
                            // scales are comparable for equal-length terms.
                            let gap = log(Double(word.frequency)) - charPrior - cohesion
                            cost -= min(6, max(0, gap - 5))
                        }
                        let intrinsic = background + cohesion
                        if let intrinsicHead {
                            cost += (single ? 0.8 : 0.5) * (intrinsic - intrinsicHead)
                        } else {
                            intrinsicHead = intrinsic
                        }
                    }
                    // The sentence boundary is only a weak signal after a
                    // committed prefix. Three Hanzi completely determine the
                    // four-gram ending, regardless of earlier hypotheses.
                    let ending: Double
                    if edge.end != n { ending = 0 }
                    else if !single { ending = 1 }
                    else if size > 1 { ending = 0.45 }
                    else { ending = history > 65535 ? 0.16 : 0 }
                    if ending > 0 && size >= 3 {
                        cost -= ending * model.gain(history: suffix, next: AssociationModel.ending, length: 1)
                    }
                    for (offset, step) in beam[start].enumerated() {
                        // A stem can match many syllables. Explore its lower
                        // frequency alternatives only on the leading paths.
                        if step.cost > ceiling || (novel && word.match == .partial && offset >= 2) { break }
                        let nextHistory = (step.history << (16 * size)) | suffix
                        var transition = model.gain(history: step.history, next: prefix, length: length)
                        if offset < links.count, size > 1,
                           let pair = links[offset].first(where: { $0.text == word.text }) {
                            transition += pair.source == 3 ? 4.2 : 2.5
                        }
                        if ending > 0 && size < 3 {
                            transition += ending * model.gain(history: nextHistory, next: AssociationModel.ending, length: 1)
                        }
                        // Charge once on entering a mixed path. An exact
                        // sentence should not lose to an accidental acronym.
                        let mixed = step.complete && word.match != .exact ? 4.0 : 0
                        let score = step.cost + cost - transition + mixed
                        if beam[edge.end].count == width, let last = beam[edge.end].last, last.cost <= score { continue }
                        let text = step.text + word.text
                        if let same = beam[edge.end].firstIndex(where: { $0.text == text }) {
                            if beam[edge.end][same].cost <= score { continue }
                            beam[edge.end].remove(at: same)
                        }
                        let next = Hypothesis(text: text, history: nextHistory,
                            cost: score, mask: step.mask | (word.boundaries << start),
                            complete: step.complete && word.match == .exact)
                        let position = beam[edge.end].firstIndex { $0.cost > score } ?? beam[edge.end].endIndex
                        beam[edge.end].insert(next, at: position)
                        if beam[edge.end].count > width { beam[edge.end].removeLast() }
                    }
                }
            }
        }
        return beam[n]
    }
}
