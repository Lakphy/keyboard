import Foundation
import KeyboardCore
import KeyboardPinyin
import Testing

struct CharacterCatalogTests {
    private let catalog: CharacterCatalog

    private static func load(_ source: String) throws -> CharacterCatalog {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try source.write(to: file, atomically: true, encoding: .utf8)
        return try CharacterCatalog(url: file)
    }

    init() throws {
        catalog = try Self.load("""
            一\t1\t1\t1\t
            你\t9\t7\t3\t⿰亻尔
            好\t38\t6\t3\t⿰女子
            号\t30\t5\t4\t⿱口丂
            妈\t38\t6\t1\t⿰女马
            吗\t30\t6\t0\t⿰口马
            马\t187\t3\t3\t⿹𢎘一
            麻\t200\t11\t2\t⿸广林
            """)
    }

    private func words(_ values: [String]) -> [Candidate] {
        values.enumerated().map { Candidate($0.element, consumed: $0.offset + 1) }
    }

    @Test func stableGroupsPreserveInputOffsetsAndUnknownPhrases() {
        let input = words(["你好", "马", "好", "吗", "号", "你", "妈", "一", "Q"])
        #expect(catalog.sorted(input, by: .frequency) == input)
        let radicals = catalog.sorted(input, by: .radical)
        #expect(radicals.map(\.text) == ["一", "你", "号", "吗", "好", "妈", "马", "你好", "Q"])
        #expect(radicals.map(\.consumed) == [8, 6, 5, 4, 3, 7, 2, 1, 9])
        let strokes = catalog.sorted(input, by: .strokes)
        #expect(strokes.map(\.text) == ["一", "马", "号", "好", "吗", "妈", "你", "你好", "Q"])
        let structure = catalog.sorted(input, by: .structure)
        #expect(structure.map(\.text) == ["好", "吗", "你", "妈", "号", "马", "你好", "一", "Q"])
        #expect(catalog.structure(of: "马") == "⿹𢎘一")
        #expect(catalog.structure(of: "你好") == nil)
        #expect(catalog.structure(of: "一") == nil)
    }

    @Test func emojiRequiresEmojiPresentationAndSupportsCompositeSymbols() {
        let emoji = ["😁", "❤️", "👩🏽‍💻", "🇨🇳", "1️⃣", "☕️", "🍎🍎", "✌🏽", "🏋🏻"]
        let input = words(emoji + ["", "1", "#", "©", "你好😊", "☀︎"])
        #expect(catalog.sorted(input, by: .emoji).map(\.text) == emoji)
    }

    @Test func groupLabelsUseReadableRadicalsStrokeCountsAndRootOperators() {
        #expect(catalog.groupLabel(for: "好", category: .radical) == "女")
        #expect(catalog.groupLabel(for: "你", category: .radical) == "人")
        #expect(catalog.groupLabel(for: "你", category: .strokes) == "7")
        #expect(catalog.groupLabel(for: "号", category: .structure) == "⿱")
        #expect(catalog.groupLabel(for: "一", category: .structure) == nil)
        #expect(catalog.groupLabel(for: "号", category: .frequency) == nil)
        #expect(catalog.groupLabel(for: "A", category: .radical) == nil)
        #expect(catalog.groupLabel(for: "好", category: .emoji) == nil)
    }

    @Test func refinedGroupingIncludesPhrasesAndPreservesOffsets() {
        let items = words(["你好", "妈", "😀", "好", "号", "你", "妈妈", "一", "Q"])
        let radicals = catalog.refined(items, by: .radical, spelling: "ni")
        #expect(radicals.map(\.text) == ["一", "你好", "你", "号", "妈", "好", "妈妈"])
        #expect(radicals.map(\.consumed) == [8, 1, 6, 5, 2, 4, 7])
        #expect(catalog.refined(items, by: .strokes, spelling: "ni").map(\.text)
            == ["一", "号", "妈", "好", "妈妈", "你好", "你"])
        #expect(catalog.displayGroupLabel(for: "你好", category: .radical) == "亻")
        #expect(catalog.displayGroupLabel(for: "你好", category: .strokes) == "7")
        #expect(catalog.readings(of: "你") == nil)
    }

    @Test func toneUsesOnlyThePronunciationMatchingTheFirstSyllable() throws {
        let table = try Self.load("""
            重\t166\t9\t4\t\tzhòng,chóng
            好\t38\t6\t3\t⿰女子\thǎo,hào
            绿\t120\t11\t4\t\tlǜ,lù
            """)
        let input = words(["重庆", "好", "绿"])
        #expect(table.readings(of: "重") == "zhòng, chóng")
        #expect(table.readings(of: "重庆") == nil)
        #expect(table.filtered(input, tone: 2, spelling: "chong qing") == [input[0]])
        #expect(table.filtered(input, tone: 2, spelling: "zhong").isEmpty)
        #expect(table.filtered(input, tone: 4, spelling: "zhong") == [input[0]])
        #expect(table.filtered(input, tone: 4, spelling: "hao") == [input[1]])
        #expect(table.filtered(input, tone: 4, spelling: "lv") == [input[2]])
    }

    @Test func toneMatchesFirstIdeographIgnoringLeadingPunctuation() {
        let input = words(["「你好」", "妈", "麻", "马", "号", "吗", "🤔", "字你", "妈妈", "你好号"])
        #expect(catalog.filtered(input, tone: 0) == input)
        #expect(catalog.filtered(input, tone: 1) == [input[1], input[8]])
        #expect(catalog.filtered(input, tone: 2) == [input[2]])
        #expect(catalog.filtered(input, tone: 3) == [input[0], input[3], input[9]])
        #expect(catalog.filtered(input, tone: 4) == [input[4]])
    }

    @Test(arguments: [
        ("ni hao", 3, "nǐ hao"), ("xi'an", 1, "xī'an"), ("liu", 2, "liú"),
        ("shui", 3, "shuǐ"), ("dou", 4, "dòu"), ("xie", 4, "xiè"),
        ("hao ma", 3, "hǎo ma"), ("kaixin", 1, "kāixin"), ("xi'", 1, "xī'"),
        ("lv", 4, "lǜ"), ("lve", 4, "lüè"), ("nü", 3, "nǚ"),
        ("shu r", 4, "shù r"), ("n hao", 3, "n hao"), ("", 1, ""), ("lv", 0, "lv")
    ])
    func accentGoesOnTheFirstSyllable(input: String, tone: Int, expected: String) {
        #expect(catalog.markedText(input, tone: tone) == expected)
    }

    @Test func malformedRowsAreRejected() {
        for row in ["", "你好\t9\t7\t3\t", "你\t9\t7\t3", "你\t215\t7\t3\t", "你\t9\t7\t5\t"] {
            #expect(throws: (any Error).self) { try Self.load(row) }
        }
    }

    @Test func toneAndCategoryCommandsRebuildFromTheOriginalCandidates() throws {
        let engine = PinyinEngine(lexicon: try testLexicon("""
            ma\t马\t900
            ma\t妈\t700
            ma\t麻\t400
            ni hao\t你好\t500
            """))
        engine.catalog = catalog
        let session = Composition(engine: engine)
        session.type("ma")
        for (spelling, first): (String, String?) in [("mā", "妈"), ("má", "麻"), ("mǎ", "马"), ("mà", nil), ("ma", "马")] {
            #expect(session.handle(.cycleTone) == .refresh)
            #expect(session.display == spelling)
            #expect(session.candidates.first?.text == first)
        }
        #expect(session.handle(.categorize(.strokes)) == .refresh)
        #expect(session.expanded && session.category == .strokes)
        #expect(session.handle(.categorize(.emoji)) == .refresh)
        #expect(session.category == .emoji)
        #expect(session.candidates.count == 3972)
        #expect(session.candidates.prefix(10).contains { ["🐎", "🐴"].contains($0.text) })
        #expect(session.handle(.toggleExpansion) == .refresh)
        #expect(!session.expanded && session.category == .frequency)
        #expect(session.handle(.cancel) == .clear)
        session.type("nihao")
        #expect(session.supportsCategory(.emoji))
        #expect(session.handle(.categorize(.emoji)) == .refresh)
        #expect(session.candidates.first == Candidate("👋", consumed: 5, isSupplementary: true))
        #expect(session.handle(.space) == .commit("👋"))
    }

    @Test func shippingCatalogHasUsableData() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let table = try CharacterCatalog(url: root.appending(path: "Data/characters.tsv"))
        #expect(table.structure(of: "好") == "⿰女子")
        #expect(table.filtered(words(["妈", "麻", "马", "骂"]), tone: 3).map(\.text) == ["马"])
        func lookup(_ spelling: String) -> [Candidate] {
            table.refined([], by: .structure, spelling: spelling)
        }
        #expect(lookup("mu mu").prefix(2).map(\.text) == ["林", "相"])
        #expect(lookup("mu' mu hao").first == Candidate("林", consumed: 5))
        #expect(lookup("ri yue").first == Candidate("明", consumed: 5))
        #expect(lookup("ji ji").first == Candidate("喆", consumed: 4))
        #expect(lookup("kou kou kou").first == Candidate("品", consumed: 9))
        #expect(lookup("shi").prefix(3).map(\.text) == ["十", "石", "食"])
        #expect(lookup("zzz").isEmpty)
    }
}
