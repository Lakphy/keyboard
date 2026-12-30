import Foundation
import KeyboardCore
@testable import KeyboardPinyin
import Testing

struct SentenceDecoderTests {
    private func engine(_ store: LearningStore? = nil) throws -> PinyinEngine {
        let words = try testLexicon("""
            xiang qu\t想去\t2787
            shang\t上\t600000
            shi\t是\t800000
            shang hai\t上海\t50000
            sheng huo\t生活\t76000
            shu ru fa\t输入法\t9000
            can kao\t参考\t20000
            ci ku\t词库\t100
            bei jing\t北京\t90000
            bei jing\t背景\t18000
            da\t大\t480000
            zi ji\t自己\t239007
            da zi ji\t打字机\t61
            """)
        let engine = PinyinEngine(lexicon: words, learning: store)
        let root = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        engine.languageModel = try AssociationModel(url: root.appending(path: "Data/Language/contexts.kbl"))
        return engine
    }

    @Test func contextualAbbreviationBeforeCommit() throws {
        let e = try engine()
        let inline = e.convert("shurufack")
        #expect(inline.candidates.first == Candidate("输入法词库", consumed: 9))
        #expect(inline.candidates.contains(Candidate("输入法参考", consumed: 9)))
        #expect(Set(inline.candidates.map(\.text)).count == inline.candidates.count)
        #expect(inline.markedText == "shu ru fa c k")
        #expect(e.convert("ck", preceding: "输入法", afterDeletion: false).candidates.first?.text == "词库")
        #expect(e.convert("ck").candidates.first?.text == "参考")
        e.personal = PersonalDictionary([("shurufack", "个人短语")])
        #expect(e.convert("shurufack").candidates.first?.text == "个人短语")
    }

    @Test func retroflexStemCanGrowIntoARealSyllable() throws {
        let e = try engine()
        let result = e.convert("xiangqush")
        #expect(result.candidates.first == Candidate("想去上海", consumed: 9))
        #expect(result.markedText == "xiang qu s h")
        #expect(e.convert("xiangqushang").candidates.first == Candidate("想去上", consumed: 12))
        #expect(e.convert("xiangqu'sh").markedText == "xiang qu' sh")
        #expect(e.convert("xiangqush", preceding: "", afterDeletion: true).markedText == "xiang qu sh")
    }

    @Test func exactWordOutweighsAnAccidentalSplit() throws {
        let e = try engine()
        #expect(e.convert("daziji").candidates.first == Candidate("打字机", consumed: 6))
    }

    @Test func aLearnedAbbreviationCanStillUseTheCurrentContext() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let store = LearningStore(url: file)
        defer { store.clear() }
        let e = try engine(store)
        e.learningEnabled = true
        e.continuationMemory = ContinuationMemory()
        e.recordSelection(input: "bj", text: "北京")
        #expect(e.convert("bj").candidates.first?.text == "北京")
        let row = e.convert("bj", preceding: "桌面", afterDeletion: false)
        #expect(row.candidates.first?.text == "背景")
        #expect(row.candidates.dropFirst().first?.text == "北京")
        for _ in 0..<3 { e.recordContinuation(after: "桌面", text: "北京") }
        #expect(e.convert("bj", preceding: "桌面", afterDeletion: false).candidates.first?.text == "北京")
        for _ in 0..<5 { e.recordContinuation(after: "桌面", text: "上海") }
        #expect(!e.convert("bj", preceding: "桌面", afterDeletion: false).candidates.contains { $0.text == "上海" })
    }

    @Test func confirmedAdjacencyIsSharedAcrossSpellingsAndInlineCompositions() throws {
        let e = try engine()
        let memory = ContinuationMemory()
        e.continuationMemory = memory
        e.learningEnabled = true
        func words() -> [String] {
            e.convert("ck", preceding: "输入法", afterDeletion: false).candidates.map(\.text)
        }
        let before = words()
        #expect(before.first == "词库")
        #expect(before.contains("参考"))
        e.recordContinuation(after: "输入法", text: "参考")
        #expect(words() == before)
        e.recordContinuation(after: "输入法", text: "参考")
        #expect(words().first == "参考")
        #expect(e.convert("shurufack").candidates.first == Candidate("输入法参考", consumed: 9))
        #expect(e.convert("ciku", preceding: "输入法", afterDeletion: false).candidates.first?.text == "词库")
        for _ in 0..<4 { e.recordContinuation(after: "输入法", text: "北京") }
        #expect(words().first == "参考")
        #expect(!words().contains("北京"))
        e.learningEnabled = false
        #expect(words() == before)
        #expect(e.convert("shurufack").candidates.first?.text == "输入法词库")
        e.learningEnabled = true
        e.personal = PersonalDictionary([("ck", "个人词条")])
        #expect(words().first == "个人词条")
        e.personal = PersonalDictionary()
        memory.clear()
        #expect(words() == before)
    }

    @Test func learnedSpellingCanStillUseADifferentReadingConfirmedInFull() throws {
        let store = LearningStore(url: URL.temporaryDirectory.appending(path: UUID().uuidString))
        defer { store.clear() }
        let e = try engine(store)
        e.learningEnabled = true
        e.continuationMemory = ContinuationMemory()
        e.recordSelection(input: "ck", text: "词库")
        func first() -> String? {
            e.convert("ck", preceding: "输入法", afterDeletion: false).candidates.first?.text
        }
        for _ in 0..<2 {
            #expect(first() == "词库")
            e.recordSelection(input: "cankao", text: "参考")
            e.recordContinuation(after: "输入法", text: "参考")
        }
        for _ in 0..<4 { e.recordContinuation(after: "输入法", text: "北京") }
        #expect(first() == "参考")
        #expect(e.convert("ck").candidates.first?.text == "词库")
        e.personal = PersonalDictionary([("ck", "快捷短语")])
        #expect(first() == "快捷短语")
    }

    @Test func contextualMemoryNeedsAStrongWinnerAndExactContext() {
        let memory = ContinuationMemory()
        for _ in 0..<2 { memory.record(after: "了解桌面", text: "布局") }
        var row = ["背景", "布局"]
        memory.prioritize(&row, after: "桌面")
        #expect(row == ["背景", "布局"])
        memory.prioritize(&row, after: "了解桌面")
        #expect(row == ["布局", "背景"])
        for _ in 0..<2 { memory.record(after: "了解桌面", text: "背景") }
        memory.prioritize(&row, after: "了解桌面")
        #expect(row == ["布局", "背景"])
    }

    @Test func prefixFilterKeepsAliasesAndCustomSpellings() throws {
        let lexicon = try testLexicon()
        let prefixes = try #require(lexicon.prefixes)
        for code in ["nihao", "niha", "nih", "jsji", "pingguogs", "xian"] {
            let bytes = Array(("xx" + code).utf8)
            #expect(prefixes.lengths(bytes, from: 2) & (1 << (code.count - 1)) != 0)
        }
        let e = PinyinEngine(lexicon: lexicon)
        let longest = String(repeating: "z", count: 64)
        e.personal = PersonalDictionary([(longest, "长编码"), ("jvxiang", "字面编码")])
        #expect(e.convert(longest).candidates.first == Candidate("长编码", consumed: 64))
        #expect(e.convert("jvxiang").candidates.first == Candidate("字面编码", consumed: 7))
        #expect(e.convert("xi'an").candidates.first == Candidate("西安", consumed: 5))
    }

    @Test func optionalPrefixTablePreservesAllCandidates() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Lexicon.build(tsv: "zhong guo\t中国\t5000\nzhong\t中\t9000\nguo\t国\t6000", to: file)
        let indexed = try Lexicon(url: file)
        #expect(indexed.prefixes != nil)
        let current = PinyinEngine(lexicon: indexed)
        var data = try Data(contentsOf: file)
        data[data.count - 1] ^= 1
        try data.write(to: file, options: .atomic)
        let legacy = try Lexicon(url: file)
        #expect(legacy.prefixes == nil)
        let other = PinyinEngine(lexicon: legacy)
        for code in ["zhongguo", "zhong'guo", "zg", "zhongg", "zhonggu", "zhognguo", "zhongzhongguo"] {
            #expect(current.convert(code).candidates == other.convert(code).candidates)
        }
        // Exercise every deletion position, including edits to the three
        // prefix letters and nonzero-based slices within a longer sentence.
        let spelling = Array("zhongguo".utf8)
        for i in 0...spelling.count {
            for extra in [UInt8(ascii: "x"), spelling[min(i, spelling.count - 1)]] {
                var bytes = Array("wo".utf8) + spelling
                bytes.insert(extra, at: 2 + i)
                let keys = bytes.dropFirst(2)
                let hits = indexed.corrections(keys, history: 0, model: nil)
                let reference = legacy.corrections(keys, history: 0, model: nil)
                #expect(hits.contains { $0.text == "中国" && ($0.edit == .extra || $0.edit == .repeated) })
                #expect(hits.elementsEqual(reference) {
                    $0.text == $1.text && $0.edit == $1.edit && $0.score.bitPattern == $1.score.bitPattern
                        && $0.frequency == $1.frequency && $0.offset == $1.offset
                })
            }
        }
    }
}
