import Foundation
import KeyboardCore
import KeyboardPinyin
import Testing

struct PinyinSpellingTests {
    private let engine: PinyinEngine

    init() throws {
        engine = try PinyinEngine(lexicon: testLexicon("""
            ju\t句\t8000
            ju\t居\t7000
            ju zi\t橘子\t6000
            jue\t觉\t5000
            juan\t卷\t5000
            qu\t去\t8000
            quan\t全\t7000
            xu\t需\t8000
            xue\t学\t8000
            xue xi\t学习\t9000
            xun\t寻\t8000
            lv\t绿\t8000
            lu\t路\t7000
            nv\t女\t8000
            nu\t怒\t7000
            nue\t虐\t8000
            lue\t略\t8000
            yu\t与\t8000
            you\t有\t9000
            yan\t眼\t9000
            vscode\tVSCode\t900
            javascript\tJavaScript\t900
            """))
    }

    @Test(arguments: [
        ("jv", "ju"), ("jve", "jue"), ("jvan", "juan"), ("qv", "qu"), ("qvan", "quan"),
        ("xv", "xu"), ("xve", "xue"), ("xvn", "xun"), ("xvexi", "xuexi"),
        ("xvex", "xuex"), ("jv'zi", "ju'zi"), ("qvxvexi", "quxuexi")
    ])
    func equivalentReadingsPreserveTypedLetters(alias: String, standard: String) {
        let result = engine.convert(alias)
        let expected = engine.convert(standard)
        #expect(!expected.candidates.isEmpty)
        #expect(result.candidates == expected.candidates)
        #expect(result.match == expected.match)
        #expect(result.markedText.filter { $0 != " " } == alias)
        #expect(engine.convert(alias, context: .afterDeletion).candidates ==
                engine.convert(standard, context: .afterDeletion).candidates)
    }

    @Test func aliasesDoNotCrossSeparatorsOrChangeUnrelatedReadings() {
        for (key, word) in [("lv", "绿"), ("lu", "路"), ("nv", "女"), ("nu", "怒"),
                            ("vscode", "VSCode"), ("javascript", "JavaScript")] {
            #expect(engine.convert(key).candidates.first == Candidate(word, consumed: key.count))
        }
        #expect(!engine.convert("yv").candidates.contains { $0.text == "与" })
        #expect(engine.convert("yvyan").markedText == "y v yan")
        #expect(engine.convert("yvyan").candidates.first == Candidate("有v眼", consumed: 5))
        #expect(!engine.convert("x've").candidates.contains { $0.text == "学" })
        #expect(engine.convert("jv'zi").candidates.contains(Candidate("句", consumed: 3)))
    }

    @Test func literalVAndPersonalShortcutsKeepPriority() {
        let session = Composition(engine: engine)
        session.type("v")
        #expect(session.candidates.isEmpty)
        #expect(session.handle(.space) == .commit("v"))
        engine.personal = PersonalDictionary([("v", "自定义"), ("ju", "举"), ("jv", "JV"), ("xue xi", "学系")])
        #expect(engine.convert("v").candidates.first?.text == "自定义")
        #expect(engine.convert("jv").candidates.first?.text == "JV")
        #expect(engine.convert("ju").candidates.first?.text == "举")
        #expect(engine.convert("xvexi").candidates.first?.text == "学系")
        #expect(engine.convert("qvxvexi").candidates.first?.text == "去学系")
    }

    @Test func tabAndReturnRespectTheSpellingActuallyTyped() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try """
            句\t30\t5\t4\t\tjù
            居\t44\t8\t1\t\tjū
            学\t39\t8\t2\t\txué
            略\t102\t11\t4\t⿰田各\tlüè
            虐\t141\t9\t4\t\tnüè
            """.write(to: file, atomically: true, encoding: .utf8)
        let table = try CharacterCatalog(url: file)
        engine.catalog = table
        let session = Composition(engine: engine)
        for code in ["jv", "qv", "xv", "xve", "xvexi", "nue"] {
            session.type(code)
            let display = session.display, candidates = session.candidates
            #expect(session.handle(.cycleTone) == .refresh)
            #expect(session.display == display)
            #expect(session.candidates == candidates)
            #expect(session.handle(.enter) == .commit(code))
        }
        session.type("ju")
        #expect(session.handle(.cycleTone) == .refresh)
        #expect(session.display == "jū")
        #expect(session.candidates.first?.text == "居")
        #expect(session.handle(.enter) == .commit("jū"))
        session.type("xvexi")
        #expect(session.handle(.space) == .commit("学习"))
        let words = [Candidate("略", consumed: 3), Candidate("虐", consumed: 3)]
        #expect(table.markedText("lue", tone: 1) == "luē")
        #expect(table.markedText("nue", tone: 1) == "nue")
        #expect(table.filtered(words, tone: 4, spelling: "lue") == [words[0]])
        #expect(table.filtered(words, tone: 4, spelling: "lve") == [words[0]])
        #expect(table.filtered(words, tone: 4, spelling: "nve") == [words[1]])
    }
}
