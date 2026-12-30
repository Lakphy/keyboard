import Foundation
import KeyboardCore
import KeyboardEnglish
import KeyboardPinyin
import Testing

struct MixedCandidateTests {
    private let english = EnglishEngine(vocabulary: "hello help you young world work keyboard key Tuesday women")

    private func primary(_ match: Conversion.Match, _ spelling: String = "he l") -> Conversion {
        Conversion(markedText: spelling, candidates: ["合理", "荷兰", "河流", "合力"].map {
            Candidate($0, consumed: 3)
        }, match: match)
    }

    @Test func completeReadingProtectsAllNineDigitsAndOffersOnlyExactEnglish() {
        let chinese = (1...12).map { Candidate("词\($0)", consumed: 3) }
        let full = Conversion(markedText: "you", candidates: chinese, match: .full)
        let result = english.mixing(input: "you", primary: full)
        #expect(result.candidates.prefix(9).elementsEqual(chinese.prefix(9)))
        #expect(result.candidates[9] == Candidate("you", consumed: 3, isSupplementary: true))
        #expect(result.candidates.filter { !$0.isSupplementary } == chinese)
        #expect(english.mixing(input: "hel", primary: primary(.full)).candidates == primary(.full).candidates)
    }

    @Test func partialReadingsKeepTheFirstThreeChineseChoicesAndTheMarkedText() {
        for match in [Conversion.Match.abbreviated, .partial] {
            let reading = primary(match)
            let result = english.mixing(input: "hel", primary: reading)
            #expect(result.markedText == "he l")
            #expect(result.candidates.map(\.text) == ["合理", "荷兰", "河流", "hello", "合力"])
            let exact = english.mixing(input: "key", primary: reading)
            #expect(exact.candidates.dropFirst(3).prefix(2).map(\.text) == ["key", "keyboard"])
        }
    }

    @Test func weakReadingsAllowEnglishToLeadWithoutDuplicatingExistingWords() {
        let reading = Conversion(markedText: "wo r", candidates: [
            Candidate("我人", consumed: 3), Candidate("world", consumed: 3), Candidate("我", consumed: 2)
        ])
        let result = english.mixing(input: "wor", primary: reading)
        #expect(result.markedText == "wor")
        #expect(result.candidates.map(\.text) == ["world", "work", "我人", "我"])
        #expect(result.candidates.first == Candidate("world", consumed: 3, isSupplementary: true))
        #expect(result.candidates.last?.consumed == 2)
    }

    @Test func exactEnglishLeaderKeepsItsEmojiAheadOfCompletions() {
        let english = EnglishEngine(vocabulary: "coffee coffees")
        let row = Conversion(markedText: "co f fe e", candidates: [
            Candidate("从", consumed: 2), Candidate("☕", consumed: 6, isSupplementary: true)
        ])
        let result = english.mixing(input: "coffee", primary: row)
        #expect(result.candidates.map(\.text) == ["coffee", "☕", "coffees", "从"])
        #expect(result.candidates[1] == row.candidates[1])
    }

    @Test func noMixingForShortCodesBoundariesAndNumbers() {
        for input in ["h", "he", "hel'", "hel1", "HeL", "xxq"] {
            let reading = primary(.fallback)
            #expect(english.mixing(input: input, primary: reading).candidates == reading.candidates)
        }
    }

    @Test func fallbackWithALiteralInitialCannotDisplaceAnExactEnglishWord() {
        let engine = EnglishEngine(vocabulary: "in is it if image")
        for word in ["in", "is", "it", "if", "im"] {
            let primary = Conversion(markedText: "i " + word.suffix(1),
                                     candidates: [Candidate("i你", consumed: 2)], match: .literalPrefix)
            let mixed = engine.mixing(input: word, primary: primary)
            #expect(mixed.candidates.first?.text == (word == "im" ? "i你" : word))
        }
    }

    @Test func aSharedBrandNameKeepsItsPositionWithoutTrainingPinyin() {
        let engine = EnglishEngine(vocabulary: "Swift SwiftUI")
        let swift = Conversion(markedText: "swift", candidates: [Candidate("Swift", consumed: 5)], match: .full)
        let result = engine.mixing(input: "swift", primary: swift)
        #expect(result.candidates == [Candidate("Swift", consumed: 5, isSupplementary: true)])
    }

    @Test func unrankedSystemWordsCannotDisplaceChinese() throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try "danton\n".write(to: url, atomically: true, encoding: .utf8)
        english.dictionary = try EnglishDictionary(contentsOf: url)
        let reading = primary(.fallback, "dan ton")
        let result = english.mixing(input: "danton", primary: reading)
        #expect(result.candidates.map(\.text) == ["合理", "荷兰", "河流", "danton", "合力"])
        #expect(result.markedText == reading.markedText)
    }

    @Test func choosingAnEnglishCompletionNeverTrainsPinyin() throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "test.kbd")
        try Lexicon.build(tsv: """
            he li\t合理\t8893
            he lan\t荷兰\t1815
            he liu\t河流\t1790
            he li\t合力\t1100
            tu\t图\t20548
            e\t额\t12039
            """, to: url)
        let learning = LearningStore(url: dir.appending(path: "learning.json"))
        defer { learning.flush() }
        let pinyin = try PinyinEngine(lexicon: Lexicon(url: url), learning: learning)
        pinyin.learningEnabled = true
        let session = Composition(engine: pinyin, suggestions: english)
        func type(_ text: String) {
            for c in text { _ = session.handle(.character(c)) }
        }
        type("hel")
        #expect(session.handle(.character("4")) == .commit("hello"))
        type("hel")
        #expect(session.candidates.first?.text == "合理")
        #expect(session.handle(.character("2")) == .commit("荷兰"))
        type("hel")
        #expect(session.candidates.first?.text == "荷兰")
        #expect(session.candidates.last == Candidate("hello", consumed: 3, isSupplementary: true))
        #expect(session.handle(.enter) == .commit("hel"))
        type("tue")
        #expect(session.handle(.space) == .commit("图额"))
        pinyin.personal = PersonalDictionary([(code: "wor", text: "我的词")])
        type("wor")
        #expect(session.handle(.space) == .commit("我的词"))
    }
}
