import Foundation
@testable import KeyboardPinyin
import Testing

struct ContinuationFusionTests {
    private let folder = URL(filePath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Data/Language")

    @Test func loadedWeightsRejectInvalidLengthsAndNonFiniteValues() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        var data = try Data(contentsOf: folder.appending(path: "fusion.kbf"))
        try data.prefix(120).write(to: file)
        #expect(throws: (any Error).self) { try ContinuationScorer(url: file) }
        data.replaceSubrange(4..<8, with: [0,0,128,127])
        try data.write(to: file)
        #expect(throws: (any Error).self) { try ContinuationScorer(url: file) }
    }

    @Test func cachedRetrievalAndIndependentExtractionMatch() throws {
        let association = try AssociationModel(url: folder.appending(path: "contexts.kbl"))
        let model = try ContextModel(directory: folder)
        let scorer = try ContinuationScorer(url: folder.appending(path: "fusion.kbf"))
        let workspace = ContextWorkspace()
        #expect(scorer.general != nil)
        let baseURL = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: baseURL) }
        let packed = try Data(contentsOf: folder.appending(path: "fusion.kbf"))
        try (Data("KBF1".utf8) + packed.suffix(545 * 4)).write(to: baseURL)
        let legacy = try ContinuationScorer(url: baseURL)
        var compared = 0
        for text in ["我想去北京", "我觉得今天", "软件工程", "软件工程需要", "这个项目", "今天我们一起出去吃好吃的东西然后去", "我会继续改进这个输入法的"] {
            let history = AssociationModel.history(text)
            let cache = AssociationModel.Evidence()
            let row = association.predictions(history, after: text, limit: 9, evidence: cache)
            #expect(row == association.predictions(history, after: text, limit: 9))
            let a = ContinuationFusion.choices(row, after: text, association: association,
                                              model: model, workspace: workspace, evidence: cache, recall: scorer.recall)
            let b = ContinuationFusion.choices(row, after: text, association: association,
                                              model: model, workspace: ContextWorkspace(), recall: scorer.recall)
            #expect(a.map(\.features) == b.map(\.features))
            #expect(a.map(\.additional) == b.map(\.additional))
            #expect(a.count <= 24)
            #expect(a.map(\.word) == b.map(\.word))
            guard a.count >= 2 else { continue }
            compared += 1
            var result = row
            scorer.rerank(&result, choices: a, protect: true)
            #expect(result.first == row.first)
            #expect(result.count == row.count && result.count == Set(result).count)
            let original = ContinuationFusion.choices(row, after: text, association: association,
                                                     model: model, workspace: workspace, evidence: cache)
            #expect(a.filter(\.primaryPool).map(\.word) == original.map(\.word))
            var old = row
            legacy.rerank(&old, choices: original, protect: true)
            #expect(old.prefix(7) == result.prefix(7))
            #expect(Set(result).subtracting(old).count <= 1)
            #expect(Set(result).subtracting(row).count <= 2)
            #expect(row.filter { $0.count == 1 }.allSatisfy(result.contains))
            #expect(!model.hasCoreML)
        }
        #expect(compared >= 4)
    }

    @Test func optionalRecallIndexValidatesBoundariesAndLegacyModelsStillLoad() throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let indexURL = url.appending(path: "recall.kby"), head = url.appending(path: "fusion.kbf")
        let index = try RecallIndex(url: folder.appending(path: "recall.kby"))
        #expect(index.evidence(after: "今天。我想").isEmpty)
        let scores = index.evidence(after: "今天我想去")
        #expect(!scores.isEmpty)
        #expect(scores.values.contains { $0.hits > 0 })
        try Data(repeating: 0, count: 24).write(to: indexURL)
        #expect(throws: (any Error).self) { try RecallIndex(url: indexURL) }
        try Data(contentsOf: folder.appending(path: "fusion.kbf")).write(to: head)
        #expect(throws: (any Error).self) { try ContinuationScorer(url: head) }
        try (Data("KBF1".utf8) + Data(count: 545 * 4)).write(to: head)
        let legacy = try ContinuationScorer(url: head)
        #expect(legacy.recall == nil)
        #expect(legacy.primary.logit(.zero, .zero) == 0)
    }

    @Test func shortAndBrokenContextsHaveNoNeuralOverrides() throws {
        let association = try AssociationModel(url: folder.appending(path: "contexts.kbl"))
        let model = try ContextModel(directory: folder)
        for text in ["", "输入法", "软件工程。今天", "中文标点!"] {
            let choices = ContinuationFusion.choices(["输入", "软件"], after: text,
                association: association, model: model, workspace: ContextWorkspace())
            #expect(choices.isEmpty)
        }
    }
}
