import Foundation
import KeyboardCore
@testable import KeyboardPinyin
import Testing

struct TopicIndexTests {
    private let root = URL(filePath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Data/Language")

    private func fixture() -> Data {
        let key = AssociationModel.history("运动")
        let bucket = (key &* 0x9e3779b97f4a7c15) >> 63
        var data = Data()
        func write(_ value: UInt64, _ width: Int = 4) {
            for i in 0..<width { data.append(UInt8(truncatingIfNeeded: value >> (8 * i))) }
        }
        for value: UInt64 in [0x3153424b, 64, 1, 1, 52, 0, 0, 1 - bucket, 1] { write(value) }
        write(key, 8)
        write(0)
        write(1, 2)
        write(80, 2)
        write(AssociationModel.history("健身"), 8)
        write(65535, 2)
        write(32768, 2)
        return data
    }

    @Test func distantWordsDecayAndNeverCrossBoundaries() throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try fixture().write(to: url)
        let index = try TopicIndex(url: url)
        let destination = AssociationModel.history("健身")
        #expect(index.evidence(after: "爱运动")[destination]?.adjacent == 1)
        let near = try #require(index.evidence(after: "运动后")[destination])
        let far = try #require(index.evidence(after: "运动结束之后")[destination])
        #expect(near.adjacent == 0 && near.related > far.related && far.related > 0)
        #expect(index.evidence(after: "运动运动后")[destination]?.related == near.related)
        #expect(index.evidence(after: "运动。之后").isEmpty)
        #expect(index.evidence(after: "运动" + String(repeating: "前", count: 12)).isEmpty)
        #expect(index.evidence(after: "").isEmpty)
    }

    @Test func invalidOffsetsAndTruncationFailClosed() throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let data = fixture()
        for (pos, byte) in [(28, 7), (44, 12), (44, 1), (48, 2), (48, 0), (48, 193)] {
            var corrupt = data
            corrupt[pos] = UInt8(byte)
            try corrupt.write(to: url, options: .atomic)
            #expect(try TopicIndex(url: url).evidence(after: "运动").isEmpty)
        }
        for n in [0, 23, 24, 51, 63] {
            try data.prefix(n).write(to: url, options: .atomic)
            #expect(throws: AssociationModel.Failure.self) { try TopicIndex(url: url) }
        }
    }

    @Test func firstConsonantKeepsTheCharacterAndCompletesKnownReadings() throws {
        let lex = try testLexicon("""
        tian\t天\t8000
        ta\t他\t4000
        tian qi\t天气\t1200
        wan shang\t晚上\t600
        """)
        let engine = PinyinEngine(lexicon: lex)
        engine.languageModel = try AssociationModel(url: root.appending(path: "contexts.kbl"))
        let result = engine.convert("t", preceding: "今天", afterDeletion: false)
        #expect(result.candidates.first?.text == "天")
        #expect(result.candidates.contains(Candidate("天气", consumed: 1, isSupplementary: true)))
        #expect(!result.candidates.contains { $0.text == "晚上" })
        #expect(!engine.convert("t").candidates.contains { $0.text == "天气" })
        #expect(!engine.convert("t", preceding: "今天！", afterDeletion: false).candidates.contains { $0.text == "天气" })
    }

    @Test func verbSurvivesAnInterveningMeasurePhrase() throws {
        let model = try AssociationModel(url: root.appending(path: "contexts.kbl"))
        let key = AssociationModel.history("打开一下")
        #expect(AssociationModel.predicate(before: key, context: "打开一下") == AssociationModel.history("打开"))
        #expect(AssociationModel.predicate(before: key, context: "打开。一下") == 0)
        let signals = model.abbreviationEvidence(after: "打开一下")
        #expect((signals[AssociationModel.history("微信")] ?? 0) > 1)
    }
}
