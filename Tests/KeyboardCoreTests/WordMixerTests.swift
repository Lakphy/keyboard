import Foundation
import Testing
@testable import KeyboardPinyin

struct WordMixerTests {
    @Test func packedMentionsPreserveUnicodeLookup() {
        for context in ["", "今", "今天今天去北京大学", "北京大学北京", "去，今天", "我去𠮷野家", "今天\u{fe00}"] {
            let mentions = WordMixer.Mentions(context)
            for word in ["今天", "天今", "北京", "大学", "野家", "天去北", "北京大学", "今天去北", "大学北京", "今天大学"] {
                let key = AssociationModel.history(word)
                #expect(mentions.contains(key, length: word.utf16.count, fallback: context.contains(word)) == context.contains(word))
            }
        }
    }

    private let root = URL(filePath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    @Test func referenceLogitsAndAcceleratorParity() throws {
        let model = try WordMemory(url: root.appending(path: "Data/Language/memory.kbm"))
        #expect(model.prediction(after: "短前文") == nil)
        #expect(model.prediction(after: "前面的文字，中文") == nil)
        #expect(model.prediction(after: "今天吃什么", limit: 0) == nil)
        let fixture = try String(contentsOf: root.appending(path: "Tests/Regression/memory_reference.tsv"), encoding: .utf8)
        #expect(fixture.split(separator: "\n").count == 6)
        for round in 0...1 {
            if round == 1 { model.compile() }
            for line in fixture.split(separator: "\n") {
                let fields = line.split(separator: "\t")
                let word = String(fields[1])
                let p = try #require(model.prediction(after: String(fields[0])))
                let first = try #require(p.ranked.first)
                #expect(first.key == AssociationModel.history(word))
                #expect(abs(first.score - Float(fields[2])!) < 0.0003)
                let character = try #require(model.firstCharacter(word.utf16.first!, in: p))
                #expect(abs(character - Float(fields[3])!) < 0.0003)
                #expect(p.ranked.count == 32 && Set(p.ranked.map(\.key)).count == 32)
                #expect(model.logit(first.key, in: p) == first.score)
            }
        }
    }

    @Test func invalidWeightsAndMissingOptionalFilesAreRejected() throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appending(path: "memory.kbm")
        try Data("KMM1".utf8).write(to: path)
        #expect(throws: (any Error).self) { _ = try WordMemory(url: path) }
        #expect(throws: (any Error).self) { _ = try WordMixer(in: dir) }
        try (Data("KBJ1".utf8) + Data(repeating: 255, count: 2180)).write(to: dir.appending(path: "mix.kbj"))
        #expect(throws: (any Error).self) { _ = try WordMixer(in: dir) }
    }

    @Test func protectedWordsAndCharactersKeepTheirSlots() throws {
        let mix = try WordMixer(in: root.appending(path: "Data/Language"))
        var row = ["今天", "明天", "我", "晚上", "早晨", "去", "北京"]
        let pool = ["晚上", "早晨", "北京", "天气"].map { WordMixer.Item(word: $0, features: .zero) }
        mix.combine(&row, pool: pool, topics: ["天气": 3])
        #expect(row.prefix(3) == ["今天", "明天", "我"])
        #expect(row[3] == "天气" && row[5] == "去")
        #expect(Set(row).count == 7)
        let all = pool + ["今天", "明天"].map { WordMixer.Item(word: $0, features: .zero) }
        mix.combine(&row, pool: all, topics: ["天气": 3], protect: false)
        #expect(row.prefix(4) == ["天气", "今天", "我", "明天"])
        #expect(Set(row).count == 7)
    }
}
