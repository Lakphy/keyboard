import Foundation
@testable import KeyboardPinyin
import Testing

struct ExpertRankerTests {
    private let root = URL(filePath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Data/Language")

    private func term(_ text: String, cue: Float = 0) -> InitialsRanker.Entry {
        .init(key: AssociationModel.history(text), score: 10, prior: 8, lift: 0, link: 0, cue: cue)
    }

    @Test func projectedLogitsDistinguishMeaningsAndStayBounded() throws {
        let index = try InitialsIndex(url: root.appending(path: "initials.kbr"))
        let expert = try #require(index.expert)
        let row = [term("北京"), term("比较"), term("毕竟"), term("班级")]
        func scores(_ context: String) -> SIMD16<Float> {
            expert.adjustments(row, after: context, history: AssociationModel.history(context), length: 2)
        }
        let place = scores("今天打算坐车去")
        let adjective = scores("我昨晚觉得这个")
        #expect(place[0] > place[1])
        #expect(adjective[0] < adjective[1])
        for i in 0..<16 {
            #expect(abs(place[i]) <= 2 && abs(adjective[i]) <= 2)
            if i >= row.count { #expect(place[i] == 0 && adjective[i] == 0) }
        }
        // Identical four-character histories still use the earlier sentence.
        #expect(scores("想去旅游我们还是") != scores("要做评测我们还是"))
        #expect(scores("想去旅游。我们还是") == scores("要做评测。我们还是"))
    }

    @Test func insufficientEvidenceMakesNoChange() throws {
        let expert = try ExpertRanker(url: root.appending(path: "expert.kbe"))
        let a = term("北京"), b = term("比较")
        let context = "今天打算坐车去"
        for (row, left, length) in [
            ([a,b], "我想去", 2), ([a,b], "今天。想去", 2),
            ([term("北京", cue: 6.5),b], context, 2),
            ([term("A"),a,b], context, 2), ([a,term("B")], context, 2),
            ([a], context, 2), ([], context, 2), (Array(repeating: a, count: 17), context, 2),
            ([a,b], context, 1), ([a,b], context, 5)
        ] {
            let score = expert.adjustments(row, after: left, history: AssociationModel.history(left), length: length)
            #expect(score == .zero)
        }
    }

    @Test func invalidOrTruncatedResourceFallsBack() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let data = try Data(contentsOf: root.appending(path: "expert.kbe"), options: .mappedIfSafe)
        for size in [0, 19, 310_000] {
            try data.prefix(size).write(to: path)
            #expect(throws: AssociationModel.Failure.self) { try ExpertRanker(url: path) }
        }
        var broken = Data(data.prefix(310_000))
        broken.replaceSubrange(4..<12, with: repeatElement(UInt8.max, count: 8))
        try broken.write(to: path)
        #expect(throws: AssociationModel.Failure.self) { try ExpertRanker(url: path) }
    }
}
