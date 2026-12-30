import Foundation
import KeyboardCore
@testable import KeyboardPinyin
import Testing

struct PredictiveSpellingTests {
    private func engine() throws -> PinyinEngine {
        let e = PinyinEngine(lexicon: try testLexicon("""
            ji shu\t技术\t8400
            ji suan ji\t计算机\t7300
            ji suan ji\t计算机\t7100
            ji suan\t计算\t9600
            shi\t是\t99000
            sha\t啥\t67000
            shai\t晒\t7000
            shang hai\t上海\t9500
            bai e ji\t白垩纪\t300
            bei jing\t北京\t9000
            ni\t你\t100
            hao\t好\t500
            ni hao\t你好\t550
            ju\t句\t700
            ju hua\t句话\t900
            """))
        let root = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        e.languageModel = try AssociationModel(url: root.appending(path: "Data/Language/contexts.kbl"))
        return e
    }

    @Test func prefixHintsNeedEvidenceAndCannotTeachAShortcut() throws {
        let e = try engine()
        let c = Composition(engine: e)
        c.context = "我在学习"
        var learned = false
        c.onSelection = { _, _ in learned = true }
        c.type("js")
        let i = try #require(c.candidates.firstIndex { $0.text == "计算机" })
        #expect(i > 0 && i < 9)
        #expect(c.candidates[i] == Candidate("计算机", consumed: 2, isSupplementary: true))
        #expect(c.candidates.filter { $0.text == "计算机" }.count == 1)
        #expect(c.handle(.select(i)) == .commit("计算机"))
        #expect(!learned)
        for (code, context, deleted) in [("js", "", false), ("js", "学习。", false),
                                          ("j's", "学习", false), ("js", "学习", true)] {
            let words = e.convert(code, preceding: context, afterDeletion: deleted).candidates
            #expect(!words.contains { $0.text == "计算机" })
        }
        e.personal = PersonalDictionary([("js", "私有短语")])
        let words = e.convert("js", preceding: "学习", afterDeletion: false).candidates
        #expect(words.first?.text == "私有短语")
        #expect(!words.contains { $0.isSupplementary })
    }

    @Test func ambiguousSyllableKeepsItsExactReadingAndItsMixedAlternative() throws {
        let e = try engine()
        for code in ["sha", "shai"] {
            let result = e.convert(code, preceding: "我想去", afterDeletion: false)
            #expect(result.candidates.first?.text == (code == "sha" ? "啥" : "晒"))
            #expect(result.markedText == code)
            #expect(result.candidates.prefix(5).contains(Candidate("上海", consumed: code.count)))
        }
        let refined = e.convert("bej", preceding: "我想去", afterDeletion: false)
        #expect(refined.candidates.first == Candidate("北京", consumed: 3))
        #expect(refined.markedText == "be j")
    }

    @Test func incrementalAndFreshConversionsAgreeAfterEditsAndPreferenceChanges() throws {
        let e = try engine()
        let workspace = SpellingSession(engine: e)
        var hits = 0
        let codes = ["n","ni","nih","niha","nihao","niha","nih","n'ih","ni'h","nihao",
                     "nihaojv","nihaoju","nihaojvhua","nihaojuhua","nihaoji","nihaojis","js","sha","shai",
                     String(repeating: "n", count: 64), "nihao"]
        for (i, code) in codes.enumerated() {
            let context = i.isMultiple(of: 2) ? "我想去" : "我在学习"
            if i == 6 { e.personal = PersonalDictionary([("ni", "专用")]) }
            if i == 9 { e.personal = PersonalDictionary() }
            let deleted = i > 0 && code.count < codes[i-1].count
            let fresh = e.convert(code, preceding: context, afterDeletion: deleted)
            let cached = workspace.convert(code, preceding: context, afterDeletion: deleted)
            #expect(cached.candidates == fresh.candidates)
            #expect(cached.markedText == fresh.markedText)
            #expect(cached.match == fresh.match)
            hits += workspace.graph.reused
        }
        #expect(hits > 0)
        workspace.reset()
        _ = workspace.convert("nihao", preceding: "", afterDeletion: false)
        #expect(workspace.graph.reused == 0)
    }

    @Test func staleReversalCannotEraseANewerChoiceOrRestoreClearedData() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let store = LearningStore(url: file)
        let memory = ContinuationMemory()
        let e = PinyinEngine(lexicon: try testLexicon(), learning: store)
        e.continuationMemory = memory
        e.learningEnabled = true
        defer { store.clear() }
        let undo = try #require(e.learnConfirmed(input: "ni", text: "拟", after: "今天"))
        let undo2 = try #require(e.learnConfirmed(input: "ni", text: "泥", after: "今天"))
        let before = store.ranked(for: "ni")
        undo()
        #expect(store.ranked(for: "ni") == before)
        undo2()
        #expect(store.ranked(for: "ni") == ["拟"])
        #expect(memory.predictions(after: "今天", baseline: [], limit: 9) == ["拟"])
        let stale = try #require(e.learnConfirmed(input: "ni", text: "泥", after: "今天"))
        memory.clear()
        store.clear()
        stale()
        #expect(store.ranked(for: "ni").isEmpty)
        #expect(memory.predictions(after: "今天", baseline: [], limit: 9).isEmpty)
    }
}
