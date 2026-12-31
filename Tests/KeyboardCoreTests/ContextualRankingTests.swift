import Foundation
import KeyboardCore
import KeyboardPinyin
import Testing

struct ContextualRankingTests {
    private func dictionary() throws -> Lexicon {
        try testLexicon("""
            bei jing\t北京\t50000
            bei jing\t背景\t12000
            bei\t北\t40000
            jing\t京\t30000
            dia\t嗲\t1341
            ma\t吗\t220136
            dai ma\t代码\t12576
            """)
    }

    @Test func provenanceDistinguishesWholeWordsAndOneEditRepairs() throws {
        let engine = PinyinEngine(lexicon: try dictionary())
        let exact = try #require(engine.convert("beijing").candidates.first)
        #expect(exact.isExactReading && !exact.isCorrection)
        #expect(engine.convert("bj").candidates.first?.isExactReading == false)
        let typo = try #require(engine.convert("diama").candidates.first)
        #expect(typo.isCorrection && !typo.isExactReading)
        #expect(typo.text == "代码" && typo.consumed == 5)
        engine.correctionEnabled = false
        let literal = engine.convert("diama")
        #expect(literal.match == .full)
        #expect(literal.candidates.first?.text == "嗲吗")
        #expect(literal.candidates.first?.isExactReading == false)
        #expect(!literal.candidates.contains { $0.isCorrection })
    }

    @Test func aSingleFullSpellingCanYieldToAnExactHomophoneOnly() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let store = LearningStore(url: file)
        defer { store.clear() }
        let engine = PinyinEngine(lexicon: try dictionary(), learning: store)
        engine.learningEnabled = true
        let session = Composition(engine: engine)
        session.type("beijing")
        #expect(session.handle(.space) == .commit("北京"))
        #expect(engine.convert("beijing").protectsFirst)
        session.context = "设置桌面"
        session.type("beijing")
        #expect(session.primaryMatch == .preferred)
        #expect(session.allowsContextualRanking)
        for kind in [Candidate.Reading.correction, .abbreviated, .unspecified] {
            #expect(!session.promoteCandidate(Candidate("背景", consumed: 7, reading: kind), revision: session.revision))
        }
        let alternative = Candidate("背景", consumed: 7, reading: .exact)
        #expect(session.promoteCandidate(alternative, revision: session.revision))
        #expect(session.handle(.space) == .commit("背景"))
        // Both readings have now been explicitly selected for this spelling.
        session.type("beijing")
        #expect(!session.allowsContextualRanking)
        #expect(session.candidates.first?.text == "背景")
        session.reset()
        store.clear()
        for _ in 0..<2 { engine.recordSelection(input: "beijing", text: "北京") }
        session.type("beijing")
        #expect(!session.allowsContextualRanking)
        #expect(!session.promoteCandidate(alternative, revision: session.revision))
        session.reset()
        engine.recordSelection(input: "bj", text: "北京")
        session.type("bj")
        #expect(!session.allowsContextualRanking)
        session.reset()
        engine.personal = PersonalDictionary([("bei jing", "背景")])
        session.type("beijing")
        #expect(!session.allowsContextualRanking)
        #expect(session.candidates.first?.text == "背景")
    }

    @Test func contextualAndScenarioPreferencesSurviveEvenWithoutTheGlobalStore() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = PinyinEngine(lexicon: try dictionary())
        engine.learningEnabled = true
        engine.scenario = .development
        try engine.configurePersonalization(directory: directory, enabled: true, scenarios: true)
        defer { engine.flushPersonalization() }
        for _ in 0..<3 {
            _ = engine.learnConfirmed(input: "beijing", text: "背景", after: "屏幕桌面", rejected: "北京")
        }
        let learned = engine.convert("beijing", preceding: "屏幕桌面", afterDeletion: false)
        #expect(learned.match == .full)
        #expect(learned.candidates.first?.text == "背景")
        #expect(learned.protectsFirst)
        engine.suppressPersonalization = true
        let isolated = engine.convert("beijing", preceding: "屏幕桌面", afterDeletion: false)
        #expect(!isolated.protectsFirst)
        #expect(isolated.candidates.first?.text == "北京")
    }

    @Test func staleVotesCannotReorderEditedOrNavigatedRows() throws {
        let session = Composition(engine: PinyinEngine(lexicon: try dictionary()))
        let alternative = Candidate("背景", consumed: 7, reading: .exact)
        session.type("beijing")
        let revision = session.revision
        #expect(session.allowsContextualRanking)
        #expect(session.handle(.move(1)) == .refresh)
        #expect(!session.promoteCandidate(alternative, revision: revision))
        session.reset()
        session.type("beijing")
        #expect(!session.promoteCandidate(alternative, revision: revision))
        #expect(session.handle(.backspace) == .refresh)
        #expect(!session.allowsContextualRanking)
        session.reset()
        session.type("bei'jing")
        #expect(!session.allowsContextualRanking)
        session.reset()
        session.type("beijing")
        #expect(session.handle(.shortenSegment) == .refresh)
        #expect(!session.allowsContextualRanking)
    }

    private final class Mixed: CandidateMixing {
        var calls = 0
        func mixing(input: String, primary: Conversion) -> Conversion {
            calls += 1
            guard input == "beijing" else { return primary }
            var row = primary.candidates
            let extras = ["🏙️", "Beijing"].map { Candidate($0, consumed: input.count, isSupplementary: true) }
            row.insert(contentsOf: extras, at: 1)
            return Conversion(markedText: primary.markedText, candidates: row, match: primary.match)
        }
    }

    @Test func promotionKeepsMixedSlotsUniqueAndLearnsTheDisplayedChoice() throws {
        let mixer = Mixed()
        let session = Composition(engine: PinyinEngine(lexicon: try dictionary()), suggestions: mixer)
        var learned: [String] = []
        session.onSelection = { learned = [$0, $1] }
        session.type("beijing")
        let revision = session.revision
        let display = session.display
        let count = session.candidates.count
        session.setRows((0..<count).map { $0..<($0+1) })
        let calls = mixer.calls
        #expect(!session.promoteCandidate(Candidate("北", consumed: 7, reading: .exact), revision: revision))
        #expect(!session.promoteCandidate(Candidate("背景", consumed: 3), revision: revision))
        #expect(!session.promoteCandidate(Candidate("背景", consumed: 7, isSupplementary: true), revision: revision))
        #expect(!session.promoteCandidate(Candidate("未验证", consumed: 7), revision: revision))
        #expect(session.promoteCandidate(Candidate("背景", consumed: 7, reading: .exact), revision: revision))
        #expect(session.candidates.prefix(4).map(\.text) == ["背景", "北京", "🏙️", "Beijing"])
        #expect(mixer.calls == calls && session.display == display)
        #expect(session.candidates.count == count)
        #expect(session.revision != revision && session.visibleDigitCount > 1)
        #expect(!session.allowsContextualRanking)
        #expect(session.handle(.character("2")) == .commit("北京"))
        #expect(learned == ["beijing", "北京"])
    }

    @Test func additionalVerifiedRepairUsesOriginalKeyCountAndPreservesReturn() throws {
        let session = Composition(engine: PinyinEngine(lexicon: try dictionary()))
        var learned: [String] = []
        session.onSelection = { learned = [$0, $1] }
        // The synthetic base dictionary omits 代码's homophone 代马.
        // The cached reading comes from an independent verified list.
        let repair = Candidate("代马", consumed: 5, reading: .correction)
        for key in [InputKey.enter, .space] {
            session.type("diama")
            let count = session.candidates.count
            #expect(session.promoteCandidate(repair, revision: session.revision))
            #expect(session.candidates.count == count + 1)
            #expect(session.candidates.first?.isCorrection == true)
            #expect(session.raw == "diama")
            #expect(session.handle(key) == .commit(key == .enter ? "diama" : "代马"))
            #expect(learned == (key == .enter ? [] : ["diama", "代马"]))
        }
    }
}
