import Foundation
import KeyboardCore
@testable import KeyboardPinyin
import Testing

struct ConfirmationTests {
    private func makeSession() throws -> Composition {
        Composition(engine: PinyinEngine(lexicon: try testLexicon()))
    }

    @Test func returnSwitchesToSelectionOnlyAfterNavigation() throws {
        let c = try makeSession()
        c.type("nihao")
        #expect(c.handle(.enter) == .commit("nihao"))
        #expect(c.handle(.enter) == .pass)
        #expect(c.handle(.space) == .pass)
        c.type("nihao")
        #expect(c.handle(.move(1)) == .refresh)
        #expect(c.handle(.enter) == .commit("👋"))
        c.type("nihao")
        #expect(c.handle(.move(1)) == .refresh)
        #expect(c.handle(.move(-1)) == .refresh)
        #expect(c.selection == 0)
        #expect(c.handle(.enter) == .commit("你好"))
        c.type("nihao")
        #expect(c.handle(.toggleExpansion) == .refresh)
        #expect(c.handle(.toggleExpansion) == .refresh)
        #expect(c.handle(.enter) == .commit("你好"))
        #expect(!c.navigating)
    }

    @Test func editingResetsReturnButLeavesGridOpenAndFocusLossIsAlwaysLiteral() throws {
        let c = try makeSession()
        c.type("niha")
        #expect(c.handle(.toggleExpansion) == .refresh)
        c.type("o")
        #expect(c.expanded && !c.navigating)
        #expect(c.handle(.enter) == .commit("nihao"))
        c.type("nihao")
        #expect(c.handle(.move(1)) == .refresh)
        #expect(c.handle(.backspace) == .refresh)
        #expect(c.handle(.enter) == .commit("niha"))
        c.type("nihao")
        #expect(c.handle(.move(1)) == .refresh)
        #expect(c.endComposition() == .commit("nihao"))
    }

    @Test func partialReturnKeepsTheRestEditableAndNeverLearnsLiteralPrefixes() throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = LearningStore(url: url)
        let engine = PinyinEngine(lexicon: try testLexicon(), learning: store)
        engine.learningEnabled = true
        let c = Composition(engine: engine)
        for key: InputKey in [.space, .enter, .cancel] {
            c.type("nihao")
            #expect(c.markedCaret == 6)
            #expect(c.handle(.shortenSegment) == .refresh)
            #expect(c.markedCaret == 2 && c.display == "ni hao")
            #expect(c.handle(.enter) == .refresh)
            #expect(c.markedCaret == 2 && c.display == "nihao" && c.raw == "hao")
            let result: InputResult = key == .space ? .commit("ni好") : key == .enter ? .commit("nihao") : .clear
            #expect(c.handle(key) == result)
            #expect(!c.isActive && c.markedCaret == 0)
        }
        #expect(store.preferred(for: "nihao") == nil)
    }

    @Test func editingAtASyllableBoundaryAndDeletingTheLastLetter() throws {
        let c = try makeSession()
        c.type("nihao")
        #expect(c.handle(.shortenSegment) == .refresh)
        #expect(c.handle(.backspace) == .refresh)
        #expect(c.raw == "nhao" && c.markedCaret == 1)
        c.type("i")
        #expect(c.raw == "nihao" && c.markedCaret == 2)
        #expect(c.handle(.enter) == .commit("nihao"))
        c.type("nihao")
        #expect(c.handle(.shortenSegment) == .refresh)
        #expect(c.handle(.space) == .refresh)
        #expect(c.display == "你hao" && c.markedCaret == 1)
        for expected in ["你ha","你h","你"] {
            #expect(c.handle(.backspace) == .refresh)
            #expect(c.display == expected)
        }
        #expect(c.isActive && c.candidates.isEmpty && c.markedCaret == 1)
        #expect(c.handle(.enter) == .commit("你"))
    }

    @Test func movingASegmentBoundaryDoesNotMoveTheCandidateHighlight() throws {
        let c = try makeSession()
        c.type("nihao")
        #expect(c.handle(.shortenSegment) == .refresh)
        #expect(c.handle(.move(1)) == .refresh)
        #expect(c.markedCaret == 4 && c.selection == 0)
        #expect(c.handle(.enter) == .refresh)
        #expect(c.display == "nihao" && c.markedCaret == 3 && c.raw == "ao")
        #expect(c.handle(.cancel) == .clear)
        c.type("nihao")
        for offset in [2, 0, 0] {
            #expect(c.handle(.shortenSegment) == .refresh)
            #expect(c.markedCaret == offset)
        }
        #expect(c.handle(.space) == .commit("你好"))
    }

    @Test func aShortCandidateDoesNotImplicitlyEnterBoundaryEditing() throws {
        let c = try makeSession()
        c.type("nihao")
        #expect(try c.select("你") == .refresh)
        #expect(c.display == "你hao" && c.markedCaret == 4)
        #expect(c.handle(.enter) == .commit("你hao"))
        c.type("nihao")
        #expect(c.handle(.shortenSegment) == .refresh)
        #expect(c.handle(.space) == .refresh)
        #expect(c.display == "你hao" && c.markedCaret == 1)
        #expect(c.handle(.endOfSpelling) == .refresh)
        #expect(c.display == "你hao" && c.markedCaret == 4)
    }

    @Test func tonesAndEmptyCategoriesResolveDifferently() throws {
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let engine = PinyinEngine(lexicon: try testLexicon())
        engine.catalog = try CharacterCatalog(url: base.appending(path: "Data/characters.tsv"))
        let c = Composition(engine: engine)
        c.type("nv")
        #expect(c.handle(.cycleTone) == .refresh)
        #expect(c.handle(.enter) == .commit("nǖ"))
        c.type("nv")
        #expect(c.handle(.cycleTone) == .refresh)
        #expect(c.handle(.space) == .commit("nv"))
        c.type("nihao")
        #expect(c.handle(.cycleTone) == .refresh)
        #expect(c.handle(.enter) == .commit("nihao"))
        for key: InputKey in [.space, .enter] {
            c.type("nihao")
            #expect(c.handle(.categorize(.structure)) == .refresh)
            #expect(c.expanded && c.candidates.isEmpty)
            #expect(c.handle(key) == .commit("你好"))
        }
    }
}
