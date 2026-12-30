import Foundation
import KeyboardCore
@testable import KeyboardPinyin
import Testing

struct InitialsIndexTests {
    private let root = URL(filePath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Data/Language")

    private func engine() throws -> PinyinEngine {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Lexicon.build(tsv: """
            bi jiao\t比较\t100000
            bei jing\t北京\t500
            bian ji\t编辑\t60
            bei jing\t背景\t60
            shi\t是\t800000
            shang hai\t上海\t400
            shi hou\t时候\t900
            la\t啦\t82000
            la\t拉\t70000
            ba\t把\t6000
            bei an\t备案\t100
            wang zhan bei an\t网站备案\t5000
            """, to: file)
        let engine = PinyinEngine(lexicon: try Lexicon(url: file))
        engine.languageModel = try AssociationModel(url: root.appending(path: "contexts.kbl"))
        return engine
    }

    @Test func strongAssociationCanShareAnExactSyllable() throws {
        let e = try engine()
        let typed = e.convert("la", preceding: "谈过", afterDeletion: false)
        #expect(typed.candidates.first == Candidate("啦", consumed: 2))
        #expect(typed.candidates.prefix(3).contains(Candidate("恋爱", consumed: 2)))
        #expect(typed.candidates.filter { $0.text == "恋爱" }.count == 1)
        #expect(!e.convert("la", preceding: "谈过。", afterDeletion: false)
            .candidates.contains { $0.text == "恋爱" })
    }

    @Test func contextUsesOnlyTheCurrentChineseSpan() throws {
        let index = try InitialsIndex(url: root.appending(path: "initials.kbr"))
        let code = Array("bj".utf8)
        let here = index.matches(code, after: "桌面")
        let isolated = index.matches(code, after: "想去。桌面")
        #expect(!here.isEmpty)
        #expect(here.map(\.word) == isolated.map(\.word))
        #expect(here.map(\.lift) == isolated.map(\.lift))
        #expect(index.matches(code, after: "想去。").isEmpty)
        #expect(index.matches([], after: "想去").isEmpty)
        #expect(index.neighbors(after: "").isEmpty)
        #expect(InitialsIndex.text(0, length: 2) == nil)
        #expect(InitialsIndex.text(AssociationModel.history("北京"), length: 3) == nil)
        let suffix = "我们还是决定明天一起出去"
        #expect(index.matches(code, after: suffix).map(\.lift) == index.matches(code, after: "桌面" + suffix).map(\.lift))
    }

    @Test func selectiveWordLiftsMatchTheFullHomophoneGroup() throws {
        let index = try InitialsIndex(url: root.appending(path: "initials.kbr"))
        let context = "我们想去"
        let letters = Array("bj".utf8)
        let group = index.readings([0x626a], after: context)
        let streamed = index.matches(letters, after: context)
        #expect(streamed.map(\.word) == group.map(\.word))
        #expect(streamed.map(\.lift.bitPattern) == group.map(\.lift.bitPattern))
        let terms = group.filter { $0.prior > 0 }.suffix(14)
        let words = try terms.map { term in
            Word(text: try #require(InitialsIndex.text(term.word, length: 2)), frequency: 100,
                 boundaries: 3, match: .short)
        }
        let head = try #require(words.first)
        for size in [1, 3, 14] {
            let expected = Dictionary(uniqueKeysWithValues: terms.prefix(size).map { ($0.word, Double($0.lift)) })
            let actual = index.wordLifts(letters[...], head: head, options: Array(words.prefix(size)), after: context)
            #expect(actual == expected)
        }
    }

    @Test func contextualSelectionPreservesPriorityAndConsumption() throws {
        let e = try engine()
        func convert(_ code: String, _ context: String) -> Conversion {
            e.convert(code, preceding: context, afterDeletion: false)
        }
        #expect(e.convert("bj").candidates.first?.text == "比较")
        #expect(convert("bj", "想去").candidates.first?.text == "北京")
        #expect(convert("b'j", "桌面").candidates.first == Candidate("背景", consumed: 3))
        #expect(convert("bj", "想去。").candidates == e.convert("bj").candidates)
        #expect(convert("ba", "网站").candidates.first?.text == "把")
        #expect(convert("ba", "网站").match == .full)
        #expect(convert("ba", "网站").candidates.prefix(3).contains { $0.text == "备案" })
        let abbreviation = convert("sh", "我要去")
        #expect(abbreviation.candidates.first == Candidate("上海", consumed: 2))
        #expect(abbreviation.match == .abbreviated)
        #expect(abbreviation.markedText == "s h")
        #expect(convert("sh", "那个").candidates.first?.text == "时候")
        #expect(e.convert("sh", preceding: "那个", afterDeletion: true).candidates.first?.text == "是")
        e.personal = PersonalDictionary([("bj", "笔记")])
        #expect(convert("bj", "想去").candidates.first?.text == "笔记")
    }

    @Test func noKeyRouteKeepsSingleAndLongWordsInPlace() throws {
        let index = try InitialsIndex(url: root.appending(path: "initials.kbr"))
        let row = ["早餐", "了", "了不起", "猫", "工作", "他", "程序", "文件", "故事"]
        let result = index.continuations(after: "他们很喜欢吃", row: row, protected: "早餐")
        #expect(result.count == row.count)
        #expect(Set(result).count == row.count)
        for i in [0, 1, 2, 3, 5] { #expect(result[i] == row[i]) }
        let engine = try engine()
        let all = engine.predictions(after: "我们很想去", limit: 9)
        for n in 1...9 {
            #expect(engine.predictions(after: "我们很想去", limit: n) == Array(all.prefix(n)))
        }
    }

    @Test func rejectsTruncatedAndMisaddressedGroups() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(repeating: 0, count: 23).write(to: file)
        #expect(throws: AssociationModel.Failure.self) { try InitialsIndex(url: file) }
        // An otherwise valid directory with a record straddling the end.
        let source = try Data(contentsOf: root.appending(path: "initials.kbr"), options: .mappedIfSafe)
        let width = Int(source[20])
        let key = UInt64(4) << 48 | 0x626a
        let slot = (key &* 0x9e3779b97f4a7c15) >> 63
        var data = Data()
        for value: UInt32 in [0x3152424B, UInt32(68 + width), 1, 1, 52, UInt32(width),
                              0, UInt32(1 - slot), 1, UInt32(truncatingIfNeeded: key),
                              UInt32(key >> 32), 1, 1] {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(Data(repeating: 0, count: width + 16))
        try data.write(to: file)
        let malformed = try InitialsIndex(url: file)
        #expect(malformed.matches(Array("bj".utf8), after: "想去").isEmpty)
    }
}
