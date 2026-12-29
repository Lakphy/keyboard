import Foundation
import KeyboardCore
import KeyboardPinyin
import Testing

struct CharacterCatalogLoadingTests {
    /// The index may be built after the source file has disappeared.
    private func load(_ text: String) throws -> CharacterCatalog {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try text.write(to: file, atomically: true, encoding: .utf8)
        return try CharacterCatalog(url: file)
    }

    @Test func mixedRowsIncludeEmptyColumnsAndLastLineWithoutTerminator() throws {
        let rows = [
            "木\t75\t4\t4\t\tmù",
            "",
            "林\t75\t8\t2\t⿰木木\tlín",
            "人\t9\t2\t2\t",
            "亻\t9\t2\t2\t⿱丿丨\t",
            "好\t38\t6\t3\t⿰女子\thǎo,hào"
        ]
        let table = try load(rows.joined(separator: "\r\n"))
        #expect(table.readings(of: "人") == nil)
        #expect(table.readings(of: "亻") == nil)
        #expect(table.readings(of: "好") == "hǎo, hào")
        #expect(table.refined([], by: .structure, spelling: "mu mu") == [Candidate("林", consumed: 4)])
        #expect(table.structure(of: "木") == nil)
    }

    @Test func malformedColumnsCannotLeakIntoTheNextRow() {
        let one = "一\t1\t1\t1\t\tyī"
        for extra in ["\t", "\t\t", "\n二\t2\t2\t", "\n\t", "\r\n" + one] {
            #expect(throws: (any Error).self) { try load(one + extra) }
        }
    }

    @Test func concurrentCopiesShareAVerifiedSnapshot() async throws {
        let table = try load("""
        吉\t30\t6\t2\t⿱士口\tjí
        喆\t30\t12\t2\t⿰吉吉\tzhé
        革\t177\t9\t2\t\tgé,jí
        鞊\t177\t15\t2\t⿰革吉\tjié
        """)
        let success = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<32 {
                group.addTask {
                    let first = table.refined([], by: .structure, spelling: "ji ji")
                    let second = table.refined([], by: .structure, spelling: "ji' ji hao")
                    return first.map(\.text) == ["喆", "鞊"]
                        && first.map(\.consumed) == [4, 4]
                        && second.map(\.consumed) == [5, 5]
                        && table.readings(of: "革") == "gé, jí"
                }
            }
            for await result in group where !result { return false }
            return true
        }
        #expect(success)
    }
}
