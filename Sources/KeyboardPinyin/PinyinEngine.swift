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

public final class PinyinEngine: ConversionEngine {
    public let language = "zh-Hans"
    private let lexicon: Lexicon
    public var personal = PersonalDictionary()
    public var learningEnabled = false
    public var catalog: CharacterCatalog?
    public var strokes: StrokeIndex?
    private let learning: LearningStore?

    public init(lexicon: Lexicon, learning: LearningStore? = nil) {
        self.lexicon = lexicon
        self.learning = learning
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

    private func convert(_ input: String, preferComplete: Bool) -> Conversion {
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
                    if cost < (routes[start]?.cost ?? .infinity) {
                        routes[start] = Route(cost: cost, text: primary.text + next.text,
                                              mask: (primary.boundaries << start) | next.mask,
                                              end: end, head: primary)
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
        if preferComplete && routes[0] == nil { return convert(input) }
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
        if let best = routes[0] {
            add(best.text, n)
            if best.head?.match == .exact && best.end == n { addNamedSymbols(best.text) }
        }
        if let best = routes[0], let symbol = Self.emoji[best.text] { add(symbol, n) }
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
        let segmentation = (routes[0]?.mask ?? 0) | forced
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
        } else if let first = routes[0], first.head == nil {
            match = .literalPrefix
        } else if hasExact || spellsSentence() {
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
        return Conversion(markedText: String(decoding: marked, as: UTF8.self), candidates: result, match: match)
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
