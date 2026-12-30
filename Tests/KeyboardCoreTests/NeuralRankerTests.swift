import Foundation
@testable import KeyboardPinyin
import Testing

struct NeuralRankerTests {
    private let folder = URL(filePath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Data/Language")
    private let history = AssociationModel.history("我想去")

    private func entry(_ word: String, score: Double, link: Float = 0,
                       cue: Float = 0) -> InitialsRanker.Entry {
        .init(key: AssociationModel.history(word), score: score, prior: 8, lift: 3,
              link: link, cue: cue, frequency: 8, crossing: 2, intrinsic: 2)
    }

    @Test func contextualChallengerCanWinWithoutChangingOtherReadings() throws {
        let index = try InitialsIndex(url: folder.appending(path: "initials.kbr"))
        let network = try #require(index.neural)
        let leader = entry("背景", score: 10)
        let rival = entry("北京", score: 9.8, link: 2)
        let tail = entry("编辑", score: 9.5)
        var row = [leader, rival, tail]
        InitialsRanker.promote(&row)
        #expect(row.first?.key == leader.key)
        InitialsRanker.promote(&row, neural: network, history: history, length: 2)
        #expect(row.map(\.key) == [rival, leader, tail].map(\.key))
    }

    @Test func guardsAreIndependentOfTheLearnedScores() throws {
        let network = try NeuralRanker(url: folder.appending(path: "neural.kbn"))
        let leader = entry("背景", score: 10)
        let rival = entry("北京", score: 9.8, link: 2)
        let row = [leader, rival]
        let guarded = [
            [entry("背景", score: 10, cue: 6.5), rival],
            [leader, entry("北京", score: 9.8)],
            [leader, entry("北京", score: 6.9, link: 2)],
            [leader, leader, leader, leader, leader, rival]
        ]
        for entries in guarded {
            #expect(network.promotion(entries, baseline: 0, history: history, length: 2) == 0)
        }
        #expect(network.promotion(row, baseline: 0, history: 0, length: 2) == 0)
        #expect(network.promotion(row, baseline: 0, history: 42, length: 2) == 0)
        #expect(network.promotion(row, baseline: 0, history: history, length: 5) == 0)
    }

    @Test func invalidOrMissingSidecarKeepsTheOriginalIndexUsable() throws {
        let manager = FileManager.default
        let temp = manager.temporaryDirectory.appending(path: UUID().uuidString)
        try manager.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: temp) }
        let url = temp.appending(path: "initials.kbr")
        try manager.createSymbolicLink(at: url, withDestinationURL: folder.appending(path: "initials.kbr"))
        let missing = try InitialsIndex(url: url)
        #expect(missing.neural == nil)
        let file = temp.appending(path: "neural.kbn")
        var data = try Data(contentsOf: folder.appending(path: "neural.kbn"))
        data[data.count - 1] ^= 1
        try data.write(to: file)
        let broken = try InitialsIndex(url: url)
        #expect(broken.neural == nil)
        #expect(!broken.matches(Array("bj".utf8), after: "我想去").isEmpty)
        try Data(data.prefix(32)).write(to: file)
        #expect(throws: AssociationModel.Failure.self) { try NeuralRanker(url: file) }
    }
}
