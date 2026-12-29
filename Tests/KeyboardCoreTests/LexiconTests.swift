import Foundation
import KeyboardPinyin
import Testing

struct LexiconTests {
    @Test func indexRoundTripPreservesFrequenciesAndUnicode() throws {
        let index = try testLexicon("""
            # Terms with overlapping syllables and a supplementary CJK character
            yi\t一\t1
            yi\t𠮷\t12
            yi\t一\t20
            yi\t已\t100
            """)
        #expect(index.count == 4)
        let engine = PinyinEngine(lexicon: index)
        #expect(engine.convert("yi").candidates.map(\.text) == ["已", "一", "𠮷"])
        #expect(engine.convert("y").candidates.first?.text == "已")
    }

    @Test(arguments: [
        "# no entries", "ni\t\t你\t1", "ni\t你", "ni\t\t2", "ni\t你\t0", "ni\t你\t-1", "NI\t你\t3",
        "nǐ\t你\t2", String(repeating: "q", count: 65) + "\t词\t9",
        "ni\t" + String(repeating: "你", count: 86) + "\t8"
    ])
    func rejectsInvalidInput(tsv: String) {
        #expect(throws: Lexicon.Failure.self) { try testLexicon(tsv) }
    }

    @Test func rejectsTruncationAndInvalidHeaders() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Lexicon.build(tsv: "ni\t你\t1", to: file)
        let data = try Data(contentsOf: file)
        for length in [0, 15, data.count - 1] {
            try data.prefix(length).write(to: file)
            #expect(throws: Lexicon.Failure.self) { try Lexicon(url: file) }
        }
        for field in [0, 4, 8, 12] {
            var damaged = data
            damaged.replaceSubrange(field..<(field + 4), with: [0, 0, 0, 0])
            try damaged.write(to: file)
            #expect(throws: Lexicon.Failure.self) { try Lexicon(url: file) }
        }
    }
}
