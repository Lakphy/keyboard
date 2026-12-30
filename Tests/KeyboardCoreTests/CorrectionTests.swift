import Foundation
import KeyboardCore
import KeyboardPinyin
import Testing

struct CorrectionTests {
    // Use the same compiler as a shipped dictionary, without relying on the
    // installed vocabulary, model, or learned preferences.
    private func makeEngine(learning: LearningStore? = nil) throws -> PinyinEngine {
        PinyinEngine(lexicon: try testLexicon("""
            dia\t嗲\t1341
            ma\t吗\t220136
            dai ma\t代码\t12576
            dao ma\t盗马\t200
            zhong\t中\t45000
            guo\t国\t30000
            zhong guo\t中国\t95000
            wo xiang\t我想\t18000
            xie\t写\t32000
            bian ji\t编辑\t4500
            """), learning: learning)
    }

    @Test func sentenceRepairPreservesTheIntactWords() throws {
        let engine = try makeEngine()
        for (code, target) in [("woxiangxiediama", "我想写代码"), ("diamabianji", "代码编辑")] {
            let conversion = engine.convert(code)
            #expect(conversion.candidates.first == Candidate(target, consumed: code.count))
            #expect(conversion.markedText.filter { $0 != " " } == code)
        }
    }

    @Test(arguments: [
        ("youyjian", "有意见", "邮件", "大家都", "发送"),
        ("ygongzuo", "有工作", "工作", "他", "找份"),
        ("dshanghai", "到上海", "上海", "我想", "我想去"),
        ("hguangzhou", "回广州", "广州", "坐高铁", "刚到"),
        ("wshuijiao", "我睡觉", "睡觉", "晚安", "早点"),
        ("hbeijing", "回北京", "北京", "我想", "我想去"),
        ("xdiannao", "修电脑", "电脑", "我会", "打开")
    ])
    func aNeighborCanBeEitherAnInitialOrAnExtraKey(
        code: String, mixed: String, repaired: String, keep: String, repair: String
    ) throws {
        let engine = PinyinEngine(lexicon: try testLexicon("""
            you yi jian\t有意见\t130
            you jian\t邮件\t16200
            you\t有\t11000
            you gong zuo\t有工作\t37
            gong zuo\t工作\t107925
            dao shang hai\t到上海\t30
            shang hai\t上海\t46654
            hui guang zhou\t回广州\t89
            guang zhou\t广州\t16646
            wo shui jiao\t我睡觉\t167
            shui jiao\t睡觉\t23044
            hui bei jing\t回北京\t637
            bei jing\t北京\t53176
            xiu dian nao\t修电脑\t123
            dian nao\t电脑\t33035
            """))
        let root = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        engine.languageModel = try AssociationModel(url: root.appending(path: "Data/Language/contexts.kbl"))
        let original = Candidate(mixed, consumed: code.count)
        let correction = Candidate(repaired, consumed: code.count)
        let neutral = engine.convert(code)
        #expect(neutral.candidates.prefix(2) == [original, correction])
        #expect(engine.convert(code, preceding: keep, afterDeletion: false).candidates.first == original)
        let result = engine.convert(code, preceding: repair, afterDeletion: false)
        #expect(result.candidates.prefix(2) == [correction, original])
        #expect(result.markedText == neutral.markedText)
        #expect(engine.convert(code, preceding: repair, afterDeletion: true).candidates.first != correction)
        engine.correctionEnabled = false
        #expect(engine.convert(code, preceding: repair, afterDeletion: false).candidates.first == original)
        engine.correctionEnabled = true
        engine.personal = PersonalDictionary([(code, "自定义")])
        #expect(engine.convert(code, preceding: repair, afterDeletion: false).candidates.first?.text == "自定义")
    }

    @Test func anInitialInversionCanLeaveALiteralPrefix() throws {
        let engine = PinyinEngine(lexicon: try testLexicon("""
            jian pan\t键盘\t4629
            jian\t见\t10000
            ji an\t吉安\t10000
            pan\t盘\t3000
            """))
        let code = "ijanpan"
        let repaired = Candidate("键盘", consumed: code.count)
        let result = engine.convert(code)
        #expect(result.match == .literalPrefix)
        #expect(result.candidates.first == repaired)
        #expect(result.candidates.contains { $0.text.hasPrefix("i") })
        #expect(result.markedText.filter { $0 != " " } == code)
        #expect(engine.convert(code, preceding: "", afterDeletion: true).candidates.first != repaired)
        let session = Composition(engine: engine)
        session.type(code)
        #expect(session.handle(.enter) == .commit(code))
    }

    @Test func omittedInitialRepairsLiteralRunButRespectsEditing() throws {
        let engine = PinyinEngine(lexicon: try testLexicon("""
            jian pan\t键盘\t4629
            an\t按\t3000
            pan\t盘\t3000
            """))
        let input = "ianpan"
        let result = engine.convert(input)
        #expect(result.candidates.first == Candidate("键盘", consumed: input.count))
        #expect(result.match == .literalPrefix)
        #expect(result.markedText.filter { $0 != " " } == input)
        #expect(engine.convert(input, preceding: "", afterDeletion: true).candidates.first?.text != "键盘")
        #expect(engine.convert("i'anpan").candidates.first?.text != "键盘")
        let session = Composition(engine: engine)
        session.type(input)
        #expect(session.handle(.enter) == .commit(input))
        session.type(input)
        #expect(session.handle(.space) == .commit("键盘"))
    }

    @Test func omittedKeyOnlyOverridesImplausibleSyllableSequences() throws {
        let engine = PinyinEngine(lexicon: try testLexicon("""
            ni\t你\t30000
            qu\t去\t30000
            niu qu\t扭曲\t1086
            huang\t黄\t40000
            fang\t方\t60000
            shuang fang\t双方\t9692
            """))
        #expect(engine.convert("huangfang").candidates.first?.text == "黄方")
        let root = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        engine.languageModel = try AssociationModel(url: root.appending(path: "Data/Language/contexts.kbl"))
        let repaired = engine.convert("huangfang")
        #expect(repaired.candidates.prefix(2).map(\.text) == ["双方", "黄方"])
        #expect(engine.convert("niqu").candidates.first?.text == "你去")
        engine.correctionEnabled = false
        #expect(engine.convert("huangfang").candidates.first?.text == "黄方")
    }

    @Test func shortExactReadingsKeepTheirSlotsAheadOfMissingKeyAlternatives() throws {
        let engine = PinyinEngine(lexicon: try testLexicon("""
            tu hu\t屠户\t16
            tu hu\t土壶\t10
            tu chu\t突出\t6200
            tu shu\t图书\t2400
            """))
        let result = engine.convert("tuhu")
        #expect(result.candidates.prefix(4).map(\.text) == ["屠户", "土壶", "突出", "图书"])
        #expect(result.candidates.prefix(4).allSatisfy { $0.consumed == 4 })
        engine.personal = PersonalDictionary([("tuhu", "自定义")])
        #expect(engine.convert("tuhu").candidates.first?.text == "自定义")
    }

    @Test func omittedKeyCannotPushAFullReadingOutOfTheVisibleNine() throws {
        let engine = PinyinEngine(lexicon: try testLexicon("""
            ti ci\t题词\t180
            ti ci\t梯次\t13
            ti ci\t题辞\t5
            ti ci\t体词\t2
            ti ci\t提词\t1
            ti cai\t题材\t2735
            ti\t提\t400
            ti\t题\t300
            ti\t体\t200
            ti\t梯\t100
            """))
        engine.correctionEnabled = false
        let before = Array(engine.convert("tici").candidates.prefix(9))
        #expect(before.last == Candidate("提词", consumed: 4))
        engine.correctionEnabled = true
        #expect(Array(engine.convert("tici").candidates.prefix(9)) == before)
    }

    @Test func nasalInversionOnlyMatchesARealSingleSyllable() throws {
        let engine = try makeEngine()
        #expect(engine.convert("zhogn").candidates.first == Candidate("中", consumed: 5))
        #expect(engine.convert("zhong").candidates.first == Candidate("中", consumed: 5))
        #expect(engine.convert("zhogn", preceding: "", afterDeletion: true).candidates.first?.text != "中")
    }

    @Test func explicitLearningProtectsTheOriginalReading() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = LearningStore(url: file)
        defer { store.flush() }
        let engine = try makeEngine(learning: store)
        engine.learningEnabled = true
        let session = Composition(engine: engine)
        session.type("diama")
        #expect(try session.select("嗲吗") == .commit("嗲吗"))
        #expect(engine.convert("diama").candidates.first?.text == "嗲吗")
        #expect(engine.convert("daima").candidates.first?.text == "代码")
        engine.learningEnabled = false
        #expect(engine.convert("diama").candidates.first?.text == "代码")
    }

    @Test func transpositionBeatsAnAccidentalSentenceButPreservesTheOriginal() throws {
        let engine = try makeEngine()
        #expect(engine.correctionEnabled)
        let result = engine.convert("diama")
        let first = try #require(result.candidates.first)
        #expect(first.text == "代码" && first.consumed == 5)
        #expect(result.candidates.contains { $0.text == "嗲吗" && $0.consumed == 5 })
        #expect(result.candidates.filter { $0.text == "代码" }.count == 1)
        #expect(result.markedText.filter { $0 != " " } == "diama")

        let session = Composition(engine: engine)
        for key: InputKey in [.enter, .space, .character("1")] {
            session.type("diama")
            #expect(session.raw == "diama")
            #expect(session.display.filter { $0 != " " } == session.raw)
            #expect(session.markedCaret == session.display.utf16.count)
            #expect(session.handle(key) == .commit(key == .enter ? "diama" : "代码"))
            #expect(!session.isActive)
        }
        session.type("diama")
        #expect(try session.select("嗲吗") == .commit("嗲吗"))
    }

    @Test(arguments: [
        "zhognguo",   // Adjacent g/n swapped.
        "zhoongguo",  // Repeated o.
        "zhngguo",    // Missing o.
        "zhonfguo",   // QWERTY f beside g.
        "zhofngguo"   // Extra f.
    ])
    func oneEditConsumesTheTypedLength(_ code: String) throws {
        let session = Composition(engine: try makeEngine())
        session.type(code)
        let word = try #require(session.candidates.prefix(5).first { $0.text == "中国" })
        #expect(word.consumed == code.count)
        #expect(session.display.filter { $0 != " " } == code)
        #expect(try session.select("中国") == .commit("中国"))
        #expect(!session.isActive)
    }

    @Test func exactWordsBoundariesInitialsAndPersonalShortcutsWin() throws {
        let engine = try makeEngine()
        // "daoma" is also one adjacent-key substitution from "daima".
        #expect(engine.convert("daoma").candidates.first?.text == "盗马")
        #expect(engine.convert("daima").candidates.first?.text == "代码")
        #expect(engine.convert("dm").candidates.first?.text == "代码")
        #expect(engine.convert("daim").candidates.first?.text == "代码")
        let separated = engine.convert("dia'ma")
        #expect(separated.candidates.first?.text == "嗲吗")
        #expect(separated.markedText.filter { $0 != " " } == "dia'ma")
        engine.personal = PersonalDictionary([("diama", "自定义短语")])
        #expect(engine.convert("diama").candidates.first?.text == "自定义短语")
    }

    @Test func disablingCorrectionRestoresTheUnmodifiedCandidateList() throws {
        let engine = try makeEngine()
        let session = Composition(engine: engine)
        session.type("diama")
        #expect(session.candidates.first?.text == "代码")
        engine.correctionEnabled = false
        _ = session.refresh()
        #expect(session.candidates.first?.text == "嗲吗")
        #expect(!session.candidates.contains { $0.text == "代码" })
        engine.correctionEnabled = true
        _ = session.refresh()
        #expect(session.candidates.first?.text == "代码")
        #expect(session.handle(.enter) == .commit("diama"))
    }

    @Test func editingUsesOriginalOffsetsAndDeletionDoesNotUndoTheEdit() throws {
        let engine = try makeEngine()
        let session = Composition(engine: engine)
        session.type("diama")
        #expect(session.handle(.backspace) == .refresh)
        #expect(session.raw == "diam")
        session.type("a")
        #expect(session.handle(.space) == .commit("代码"))

        session.type("zhongguo")
        #expect(session.handle(.shortenSegment) == .refresh)
        #expect(session.handle(.backspace) == .refresh)
        #expect(session.raw == "zhonguo")
        #expect(session.candidates.first?.text != "中国")
        #expect(engine.convert("zhonguo", preceding: "我爱", afterDeletion: true).candidates.first?.text != "中国")
        session.type("g")
        #expect(session.raw == "zhongguo")
        #expect(session.handle(.space) == .commit("中国"))
    }
}
