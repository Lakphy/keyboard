import Foundation
import KeyboardCore
import KeyboardPinyin
import Testing

struct StrokeIndexTests {
    private func load(_ contents: String) throws -> StrokeIndex {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try contents.write(to: file, atomically: true, encoding: .utf8)
        return try StrokeIndex(url: file)
    }

    @Test func strokeKeysPreserveTheRawSpanAndAllowWildcards() throws {
        let table = try load("# strokes\r\n\r\n445521311234\t寐\r\n445521\t字\r\n1234\t木")
        for (input, display, first) in [
            ("unnzzsh", "画丶丶乛乛丨一", "字"),
            ("unxzzsh", "画丶＊乛乛丨一", "字"),
            ("uhspn", "画一丨丿丶", "木")
        ] {
            let result = try #require(table.convert(input))
            #expect(result.match == .stroke)
            #expect(result.markedText == display)
            #expect(result.candidates.first == Candidate(first, consumed: input.count))
            #expect(result.candidates.allSatisfy { $0.consumed == input.count })
        }
    }

    @Test func incompleteAndUnmatchedStrokesStayEditable() throws {
        let table = try load("1\t一")
        for (input, display) in [("u", "画"), ("up", "画丿"), ("uxx", "画＊＊")] {
            let result = try #require(table.convert(input))
            #expect(result.match == .stroke)
            #expect(result.markedText == display)
            #expect(result.candidates.isEmpty)
        }
        for input in ["", "h", "U", "uH", "ua", "u1", "uh's", "user", "unnzzshi", "u＊"] {
            #expect(table.convert(input) == nil)
        }
    }

    @Test func exactCodesOutrankPrefixesAndAlternateCodesShareOneSlot() throws {
        let table = try load("""
            12341\t本
            1251\t与
            134\t大
            151\t与
            124\t下
            12\t十
            44535\t它
            44553\t它
            """)
        let result = try #require(table.convert("uhxx"))
        #expect(result.candidates.map(\.text) == ["大", "与", "下", "本"])
        #expect(table.convert("unnz")?.candidates == [Candidate("它", consumed: 4)])
    }

    @Test func laterExactRowsRemainVisibleAcrossWordBoundariesAndTheCandidateLimit() throws {
        let words = (0x4e00..<0x4ec0).compactMap { Unicode.Scalar($0) }.map { String($0) }
        let rows = words.map { "11\t" + $0 } + ["1\t〇", "1\t𠮷"]
        let table = try load(rows.joined(separator: "\n"))
        let result = try #require(table.convert("uh"))
        #expect(result.candidates.map(\.text) == ["〇", "𠮷"] + words.prefix(126))
    }

    @Test func invalidCodesOrNonIdeographsCannotCorruptTheIndex() {
        for row in ["\t一", "0\t一", "16\t二", "h\t一", "1", "1\t", "1\t一\t二", "1\t两个", "1\tA"] {
            #expect(throws: (any Error).self) { try load("1\t一\n" + row) }
        }
        #expect(throws: (any Error).self) { try load("# no entries\n") }
    }
}
