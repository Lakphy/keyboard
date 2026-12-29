import Foundation
import Testing
import KeyboardCore
@testable import KeyboardPinyin

struct LearningTests {
    private let file = URL.temporaryDirectory.appending(path: UUID().uuidString)

    @Test func remembersOnlyExplicitCompletedSelectionsAndRespectsOptOut() throws {
        defer { try? FileManager.default.removeItem(at: file) }
        let store = LearningStore(url: file)
        let lexicon = try testLexicon()
        let engine = PinyinEngine(lexicon: lexicon, learning: store)
        let session = Composition(engine: engine)
        session.type("ni")
        #expect(try session.select("拟") == .commit("拟"))
        #expect(store.preferred(for: "ni") == nil)

        engine.learningEnabled = true
        session.type("ni")
        #expect(session.handle(.enter) == .commit("ni"))
        session.type("ni")
        #expect(session.handle(.character(",")) == .commit("你，"))
        #expect(store.preferred(for: "ni") == nil)
        session.type("ni'hao")
        #expect(try session.select("拟") == .refresh)
        #expect(store.preferred(for: "ni'hao") == nil)
        #expect(try session.select("号") == .commit("拟号"))
        #expect(store.preferred(for: "ni'hao") == "拟号")
        #expect(store.preferred(for: "hao") == nil)
        store.flush()

        let restored = PinyinEngine(lexicon: lexicon, learning: LearningStore(url: file))
        #expect(restored.convert("ni'hao").candidates.first?.text == "你好")
        restored.learningEnabled = true
        #expect(restored.convert("ni'hao").candidates.first == Candidate("拟号", consumed: 6))
        restored.learningEnabled = false
        #expect(restored.convert("ni'hao").candidates.first?.text == "你好")
    }

    @Test func pendingEditsPersistOnlyLatestChoiceAndIgnoreRawText() {
        defer { try? FileManager.default.removeItem(at: file) }
        let store = LearningStore(url: file)
        store.record(input: "ni", text: "泥")
        store.record(input: "ni", text: "妮")
        store.record(input: "hao", text: "hao")
        store.flush()
        let restored = LearningStore(url: file)
        #expect(restored.preferred(for: "ni") == "妮")
        #expect(restored.preferred(for: "hao") == nil)
    }

    @Test func clearingAfterFlushCannotReplayDelayedWrite() async throws {
        defer { try? FileManager.default.removeItem(at: file) }
        let store = LearningStore(url: file)
        store.record(input: "ni", text: "拟")
        store.flush()
        #expect(LearningStore(url: file).preferred(for: "ni") == "拟")
        store.clear()
        store.flush()
        #expect(store.preferred(for: "ni") == nil)
        // Cross the debounce deadline of the *original* pending work item.
        try await Task.sleep(for: .milliseconds(600))
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(LearningStore(url: file).preferred(for: "ni") == nil)
    }

    @Test func clearingBeforeFlushCancelsPendingRecord() async throws {
        defer { try? FileManager.default.removeItem(at: file) }
        let store = LearningStore(url: file)
        store.record(input: "ni", text: "泥")
        store.clear()
        store.flush()
        try await Task.sleep(for: .milliseconds(600))
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}
