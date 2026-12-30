import Foundation
@testable import KeyboardPinyin
import Testing

struct ContinuationIndexTests {
    private let root = URL(filePath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Data/Language")

    @Test func realListsAndBoundaries() throws {
        let index = try ContinuationIndex(url: root.appending(path: "next.kbw"))
        let lookup = { (history: String) in index.lookup(AssociationModel.history(history)) }
        #expect(lookup("你在干").contains("什么"))
        #expect(lookup("周末").contains("愉快"))
        #expect(lookup("昨天。周末") == lookup("周末"))
        #expect(lookup("周末！").isEmpty)
        #expect(lookup("").isEmpty)
        #expect(lookup("他说我们一起") == lookup("我们一起"))
    }

    @Test func limitsAndCompounds() throws {
        let model = try AssociationModel(url: root.appending(path: "contexts.kbl"))
        for (prefix, suffix) in [("操作系", "统"), ("一帆", "风顺"), ("日积", "月累"), ("谢谢", "你")] {
            let key = AssociationModel.history(prefix)
            let words = model.predictions(key, limit: 9)
            #expect(words.first == suffix)
            #expect(words.count <= 9 && Set(words).count == words.count)
            for size in 0...9 {
                #expect(model.predictions(key, limit: size) == Array(words.prefix(size)))
            }
        }
    }

    // One record for 问, two buckets and a single packed two-character word.
    // A different key in the same bucket must never return a false positive.
    private func fixture(_ key: UInt64) -> Data {
        let bucket = (key &* 0x9e3779b97f4a7c15) >> 63
        var data = Data()
        func write(_ value: UInt64, _ width: Int = 4) {
            for i in 0..<width { data.append(UInt8(truncatingIfNeeded: value >> (i * 8))) }
        }
        for value: UInt64 in [0x3157424b, 53, 1, 1, 48, 0, 0, 1 - bucket, 1] { write(value) }
        write(key, 8)
        write(48)
        write(1, 1)
        write(AssociationModel.history("一下"))
        return data
    }

    @Test func lookupFallsBackAndValidatesOffsets() throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let key = AssociationModel.history("问")
        let data = fixture(key)
        try data.write(to: url)
        let index = try ContinuationIndex(url: url)
        #expect(index.lookup(AssociationModel.history("我想问")) == ["一下"])
        #expect(index.lookup(AssociationModel.history("我想喝")).isEmpty)
        for (position, byte) in [(44, 0), (44, 53), (48, 10), (48, 2), (50, 255), (52, 255)] {
            var damaged = data
            damaged[position] = UInt8(byte)
            try damaged.write(to: url, options: .atomic)
            let invalid = try ContinuationIndex(url: url)
            #expect(invalid.lookup(key).isEmpty)
        }
        for size in [0, 23, 24, 52] {
            try data.prefix(size).write(to: url, options: .atomic)
            #expect(throws: AssociationModel.Failure.self) { try ContinuationIndex(url: url) }
        }
    }

    @Test func unavailableOrInvalidIndexKeepsTheDictionary() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "contexts.kbl")
        try FileManager.default.copyItem(at: root.appending(path: "contexts.kbl"), to: url)
        let key = AssociationModel.history("谢谢")
        let expected = try AssociationModel(url: url).predictions(key, limit: 9)
        #expect(expected.first == "你")
        try Data([0]).write(to: directory.appending(path: "next.kbw"))
        let damaged = try AssociationModel(url: url)
        #expect(damaged.predictions(key, limit: 9) == expected)
    }
}
