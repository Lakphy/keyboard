import Foundation
import KeyboardCore
import KeyboardEnglish
import Testing

struct EnglishEngineTests {
    private let engine = EnglishEngine(vocabulary: "hello help Swift SwiftUI develop")

    @Test func emptyInputHasNoMarkedTextOrCandidates() {
        let result = engine.convert("")
        #expect(result.markedText.isEmpty)
        #expect(result.candidates.isEmpty)
    }

    @Test func originalSpellingLeadsAndCompletionsConsumeOnlyThePrefix() {
        for (input, expected) in [
            ("Hel", ["Hel", "Hello", "Help"]),
            ("HEL", ["HEL", "HELLO", "HELP"]),
            ("Swi", ["Swi", "Swift", "SwiftUI"]),
            ("Swift", ["Swift", "SwiftUI"]),
            ("QzX", ["QzX"])
        ] {
            let result = engine.convert(input)
            #expect(result.markedText == input)
            #expect(result.candidates == expected.map { Candidate($0, consumed: input.count) })
        }
    }

    @Test func mixedRowsFindLateExactWordsBeforeTakingOnlyNeededCompletions() {
        let vocabulary = "swimming SwiftUI swiftest swiftly Swift SWIFT"
        let local = EnglishEngine(vocabulary: vocabulary)
        func words(_ input: String, _ match: Conversion.Match) -> [String] {
            let primary = Conversion(markedText: input, candidates: [Candidate("首", consumed: input.count)],
                                     match: match)
            return local.mixing(input: input, primary: primary).candidates.map(\.text)
        }
        #expect(words("swif", .fallback) == ["SwiftUI", "swiftest", "首"])
        #expect(words("swift", .fallback) == ["Swift", "SwiftUI", "首"])
        #expect(words("swift", .literalPrefix) == ["Swift", "SwiftUI", "首"])
        #expect(words("swift", .abbreviated) == ["首", "Swift", "SwiftUI"])
        #expect(words("swif", .partial) == ["首", "SwiftUI"])
        #expect(words("swift", .preferred) == ["首", "Swift"])
        #expect(words("swift", .full) == ["首", "Swift"])
        #expect(words("swif", .stroke) == ["首"])
    }

    @Test func foldedLookupPreservesUnicodeAndFirstBrandSpelling() {
        let local = EnglishEngine(vocabulary: "Key key keyboard café Caféteria iPhone IPHONE")
        let primary = Conversion(markedText: "key", candidates: [], match: .full)
        // The Kelvin sign lowercases to ASCII, but its original spelling is
        // longer in UTF-8 and must remain a completion rather than an exact hit.
        #expect(local.mixing(input: "key", primary: primary).candidates.isEmpty)
        #expect(local.convert("key").candidates.map(\.text) == ["key", "Key", "keyboard"])
        #expect(local.convert("CAF").candidates.map(\.text) == ["CAF", "CAFÉ", "CAFÉTERIA"])
        #expect(local.convert("Caf").candidates.map(\.text) == ["Caf", "Café", "Caféteria"])
        #expect(local.recognizesMixedCase("iP"))
        #expect(!local.recognizesMixedCase("IP"))
        #expect(local.convert("iP").candidates.map(\.text) == ["iP", "iPhone"])
    }

    @Test func localDictionarySupplementsPrioritiesWithoutDuplicates() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let words = "zebra\nhellos\nhello\nhellos\nhelloworld\napple\n"
        try words.write(to: file, atomically: true, encoding: .utf8)
        let local = EnglishEngine(vocabulary: "helloworld hello HELLO hello")
        local.dictionary = try EnglishDictionary(contentsOf: file)
        #expect(local.convert("Hell").candidates.map(\.text) == ["Hell", "Helloworld", "Hello", "Hellos"])
        #expect(local.convert("HELLO").candidates.map(\.text) == ["HELLO", "HELLOWORLD", "HELLOS"])
        #expect(local.convert("Zzzz").candidates.map(\.text) == ["Zzzz"])
    }

    @Test func mixedCaseAndLiteralDigitsStayInOneWord() {
        let session = Composition(engine: engine)
        for spelling in ["SwiftUI", "sWiFt", "IPv6Pro", "DevOps2026", "v2Beta"] {
            for c in spelling {
                let key: InputKey = c.isNumber ? .literal(String(c)) : .character(c)
                #expect(session.handle(key) == .refresh)
            }
            #expect(session.raw == spelling)
            #expect(session.display == spelling)
            #expect(session.markedCaret == spelling.utf16.count)
            #expect(session.candidates.first?.text == spelling)
            #expect(session.handle(.space) == .commit(spelling))
            #expect(!session.isActive)
        }
    }

    @Test func returnPreservesSpellingUntilAnExplicitChoice() {
        let session = Composition(engine: engine)
        func typePrefix() {
            for c in "Hel" { _ = session.handle(.character(c)) }
        }
        typePrefix()
        #expect(session.handle(.enter) == .commit("Hel"))
        typePrefix()
        #expect(session.handle(.move(1)) == .refresh)
        #expect(session.handle(.enter) == .commit("Hello"))
        typePrefix()
        #expect(session.handle(.move(1)) == .refresh)
        #expect(session.endComposition() == .commit("Hel"))
    }

    @Test func deletingAndRetypingResetsTheSelectedCompletion() {
        let session = Composition(engine: engine)
        for c in "Swi" { _ = session.handle(.character(c)) }
        #expect(session.handle(.move(2)) == .refresh)
        #expect(session.handle(.backspace) == .refresh)
        #expect(session.selection == 0)
        #expect(session.display == "Sw")
        #expect(session.handle(.character("I")) == .refresh)
        #expect(session.handle(.space) == .commit("SwI"))
        #expect(session.handle(.character("V")) == .refresh)
        #expect(session.handle(.cancel) == .clear)
        #expect(session.candidates.isEmpty)
        #expect(session.handle(.enter) == .pass)
    }
}
