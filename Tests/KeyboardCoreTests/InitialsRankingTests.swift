import Foundation
import Testing
import KeyboardCore
@testable import KeyboardPinyin

struct InitialsRankingTests {
    private func engine(_ dictionary: String) throws -> PinyinEngine {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let index = folder.appending(path: "words.kbd")
        try Lexicon.build(tsv: dictionary, to: index)
        let engine = PinyinEngine(lexicon: try Lexicon(url: index))
        // A neutral KBL2 with no matching n-grams isolates lexical evidence.
        let model = folder.appending(path: "empty.kbl")
        let header: [UInt32] = [0x324c424b, 57, 1, 1, 0, 57, 0, 0, 0, 0, 1]
        var data = header.withUnsafeBytes { Data($0) }
        data.append(Data(repeating: 0, count: 13))
        try data.write(to: model)
        engine.languageModel = try AssociationModel(url: model)
        return engine
    }

    @Test func retrievesTailOnlyWithMatchingHistoryAndReading() throws {
        var entries = (0..<100).map { "hua shi\t花\(Unicode.Scalar(0x4e00 + $0)!)\t\(2000 - $0)" }
        entries += ["hui shi\t会试\t12", "gu dai hui shi\t古代会试\t500", "gu dai hui shou\t古代回收\t900"]
        let engine = try engine(entries.joined(separator: "\n"))
        let plain = engine.convert("hs")
        #expect(!plain.candidates.contains { $0.text == "会试" })
        let ranked = engine.convert("hs", preceding: "了解古代", afterDeletion: false)
        #expect(ranked.candidates.first == Candidate("会试", consumed: 2))
        #expect(!ranked.candidates.contains { $0.text == "回收" })
        #expect(ranked.match == .abbreviated)
        #expect(engine.convert("h's", preceding: "古代", afterDeletion: false).candidates.first == Candidate("会试", consumed: 3))
        let unrelated = engine.convert("hs", preceding: "去往", afterDeletion: false)
        #expect(unrelated.candidates.first == plain.candidates.first)
        #expect(!unrelated.candidates.contains { $0.text == "会试" })
    }

    @Test func fullSpellingShortcutsAndEnglishRemainAuthoritative() throws {
        let engine = try engine("""
        ba\t把\t5000
        bei an\t备案\t500
        wang zhan bei an\t网站备案\t6000
        api\tAPI\t1200
        ai pin yin\t爱拼音\t2000
        wo ai pin yin\t我爱拼音\t4000
        """)
        let result = engine.convert("ba", preceding: "网站", afterDeletion: false)
        #expect(result.candidates.first?.text == "把")
        #expect(result.match == .full)
        #expect(engine.convert("api", preceding: "我", afterDeletion: false).candidates.first?.text == "API")
        engine.personal = PersonalDictionary([("ba", "自选")])
        let custom = engine.convert("ba", preceding: "网站", afterDeletion: false)
        #expect(custom.candidates.first?.text == "自选")
        #expect(custom.match == .preferred)
    }

    @Test func competingLongInitialsUseLexicalContextWithoutCrossingPunctuation() throws {
        let engine = try engine("""
        shui long tou\t水龙头\t4000
        shi li tu\t示例图\t200
        zhi zuo shi li tu\t制作示例图\t1200
        """)
        #expect(engine.convert("slt").candidates.first?.text == "水龙头")
        #expect(engine.convert("slt", preceding: "为我制作", afterDeletion: false).candidates.first?.text == "示例图")
        #expect(engine.convert("slt", preceding: "制作。", afterDeletion: false).candidates.first?.text == "水龙头")
    }
}
