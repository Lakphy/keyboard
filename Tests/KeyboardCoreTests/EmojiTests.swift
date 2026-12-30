import Foundation
import KeyboardCore
@testable import KeyboardPinyin
import Testing

struct EmojiTests {
    private let engine: PinyinEngine

    init() throws {
        engine = try PinyinEngine(lexicon: testLexicon("""
            kai xin\t开心\t4200
            kai xin\t开新\t110
            kai xin guo\t开心果\t500
            sheng ri kuai le\t生日快乐\t10000
            kuai le\t快乐\t4200
            xiao si wo le\t笑死我了\t12000
            chi gua\t吃瓜\t6000
            wo ai ni\t我爱你\t6000
            nv cheng xu yuan\t女程序员\t4000
            """))
    }

    @Test(arguments: [
        ("shengrikuaile", "生日快乐", ["🎂", "🎉"]),
        ("xiao'si'wo'le", "笑死我了", ["😂", "🤣"]),
        ("chigua", "吃瓜", ["🍉", "👀"]),
        ("woaini", "我爱你", ["❤️", "🫶"]),
        ("kaixin", "开心", ["😁"]),
        ("nvchengxuyuan", "女程序员", ["👩‍💻"])
    ])
    func promotesAfterTheHeadOnly(code: String, first: String, glyphs: [String]) {
        let words = engine.convert(code).candidates
        #expect(words.first == Candidate(first, consumed: code.count))
        #expect(Array(words.dropFirst().prefix(glyphs.count)) ==
                glyphs.map { Candidate($0, consumed: code.count, isSupplementary: true) })
        #expect(Set(words.map(\.text)).count == words.count)
        let c = Composition(engine: engine)
        var learned = false
        c.onSelection = { _, _ in learned = true }
        c.type(code)
        #expect(c.handle(.character("2")) == .commit(glyphs[0]))
        #expect(!learned)
    }

    @Test func adjacentContextCanChangeAnIntentWithoutOverridingTheText() {
        for (context, input, symbol) in [("祝你生日", "kuaile", "🎂"), ("有点不", "kaixin", "😢"),
                                         ("我不太", "kaixin", "😔"), ("今天挺", "kaixin", "😁")] {
            let words = engine.convert(input, preceding: context, afterDeletion: false).candidates
            #expect(words.first?.text == engine.convert(input).candidates.first?.text)
            #expect(words.dropFirst().first?.text == symbol)
        }
        #expect(engine.predictions(after: "我今天有点不开心啊", limit: 9).first == "😢")
        #expect(engine.predictions(after: "我现在有点不太开心", limit: 9).first == "😔")
        #expect(engine.predictions(after: "我刚买了杯咖啡", limit: 9).first == "☕")
        #expect(engine.predictions(after: "生日快乐", limit: 1) == ["🎂"])
        #expect(engine.predictions(after: "生日快乐", limit: 0).isEmpty)
        #expect(engine.predictions(after: "生日快乐。", limit: 9).isEmpty)
        #expect(engine.predictions(after: "今天", limit: 9).isEmpty)
    }

    @Test func searchCoversEverySequenceExactlyOnceWithoutCharacterMetadata() throws {
        let source = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Data/Emoji/unicode.tsv")
        let rows = try String(contentsOf: source, encoding: .utf8).split(separator: "\n")
        let glyphs = rows.compactMap { $0.split(separator: "\t").first.map(String.init) }
        #expect(glyphs.count == 3972)
        #expect(glyphs.filter { $0.unicodeScalars.count > 1 }.count == 2770)
        let index = try #require(EmojiIndex.shared)
        #expect(index.glyphs.map { Array($0.utf8) } == glyphs.map { Array($0.utf8) })
        let noMatch = Conversion(markedText: "xxqzz", candidates: [])
        let first = engine.refine(noMatch, tone: 0, category: .emoji).candidates
        #expect(first.count == glyphs.count)
        #expect(Set(first.map(\.text)) == Set(glyphs))
        #expect(first.allSatisfy { $0.consumed == 5 && $0.isSupplementary })
        #expect(first == engine.refine(noMatch, tone: 0, category: .emoji).candidates)
        #expect(PinyinEngine.emojiName("👩🏽‍💻")?.contains("女程序员") == true)
        #expect(PinyinEngine.emojiName("1") == nil)
    }

    @Test(arguments: [
        ("caihongqi", "🏳️‍🌈"), ("zhongguoguoqi", "🇨🇳"), ("cn", "🇨🇳"),
        ("yinggelan", "🏴\u{e0067}\u{e0062}\u{e0065}\u{e006e}\u{e0067}\u{e007f}"),
        ("handshakelightskintonedarkskintone", "🫱🏻‍🫲🏿"),
        ("nvchengxuyuanzhongdengfuse", "👩🏽‍💻"), ("anjianyi", "1️⃣"),
        ("erhaijiating", "🧑‍🧑‍🧒‍🧒"), ("rainbowflag", "🏳️‍🌈"), ("xswl", "😂")
    ])
    func explicitNamesAndAliases(code: String, glyph: String) {
        let input = Conversion(markedText: code, candidates: [])
        let results = engine.refine(input, tone: 0, category: .emoji).candidates
        #expect(results.first?.text.utf8.elementsEqual(glyph.utf8) == true)
        #expect(results.first?.consumed == code.count)
    }

    @Test func languageDisambiguationHonorsSpellingAndNegation() throws {
        let model = try #require(EmojiIndex.shared)
        #expect(model.predictions(after: "我特别想睡觉").first == "🥱")
        #expect(model.predictions(after: "最近怎么样").isEmpty)
        #expect(model.predictions(after: "还没有完成").isEmpty)
        #expect(model.predictions(after: "日本").first == "🇯🇵")
        let lexical = try PinyinEngine(lexicon: testLexicon("""
            ju zhong\t剧中\t8000
            ju zhong\t举重\t900
            yao shi\t要是\t7300
            yao shi\t钥匙\t1300
            o mei guo\t哦美国\t1000
            """))
        #expect(lexical.convert("jvzhong").candidates == lexical.convert("juzhong").candidates)
        let ordinary = lexical.convert("yaoshi")
        #expect(ordinary.candidates.prefix(2).map(\.text) == ["要是", "钥匙"])
        #expect(lexical.refine(ordinary, tone: 0, category: .emoji).candidates.prefix(9).contains { $0.text == "🔑" })
        #expect(lexical.convert("omg").candidates.dropFirst().first?.text == "😱")
    }

    @Test func brokenIndexIsRejected() throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        for data in [Data(), Data(repeating: 0, count: 16), Data("EMJ1".utf8) + Data(repeating: 255, count: 28)] {
            try data.write(to: url)
            #expect(throws: Lexicon.Failure.self) { try EmojiIndex(url: url) }
        }
    }
}
