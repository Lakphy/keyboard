import Testing
@testable import KeyboardPinyin

struct ContinuationLexiconTests {
    @Test func preferLongerStemsAndRespectBoundaries() throws {
        let lexicon = try testLexicon("""
            zi ran yu yan chu li\t自然语言处理\t2600
            yu yan chu li qi\t语言处理器\t4200
            zhong hua ren min gong he guo\t中华人民共和国\t2000
            """)
        let usual = ["的", "是", "和", "还有", "处理", "朋友", "苹果", "车", "人"]
        let row = lexicon.continuations(after: "我们学习自然语言", baseline: usual)
        #expect(row == ["处理", "的", "是", "和", "还有", "朋友", "苹果", "车", "人"])
        #expect(lexicon.continuations(after: "中华人民共", baseline: usual).first == "和国")
        #expect(lexicon.continuations(after: "介绍。中华人民共", baseline: usual).first == "和国")
        #expect(lexicon.continuations(after: "中华人民。共", baseline: usual) == usual)
        #expect(lexicon.continuations(after: "中华人民共!", baseline: usual) == usual)
        #expect(lexicon.continuations(after: "中华人A民共", baseline: usual) == usual)
        #expect(lexicon.continuations(after: "", baseline: usual) == usual)
    }

    @Test func shortStemNeedsIndependentEvidenceAndNoStandaloneReading() throws {
        let lexicon = try testLexicon("""
            zhong wen shu ru fa\t中文输入法\t2600
            zhong wen shu ru\t中文输入\t1600
            shu ru fa\t输入法\t5000
            shu ru fa qie huan\t输入法切换\t900
            yi dao fei zhi lou\t移到废纸篓\t1050
            yi dao fei wu zhan\t移到废物站\t990
            """)
        let row = ["了", "入", "是", "还有", "切换"]
        #expect(lexicon.continuations(after: "中文输", baseline: row).first == "入法")
        #expect(lexicon.continuations(after: "中文输", baseline: ["了", "是"]).first == "了")
        #expect(lexicon.continuations(after: "说中文输", baseline: row).first == "了")
        #expect(lexicon.continuations(after: "输入法", baseline: ["设置", "切换"]).first == "设置")
        #expect(lexicon.continuations(after: "移到废", baseline: ["了", "纸篓"]).first == "了")
    }

    @Test func protectStandaloneWordsAmbiguityAndRareStems() throws {
        let lexicon = try testLexicon("""
            shang hai hong qiao ji chang\t上海虹桥机场\t530
            shang hai hong qiao zhan\t上海虹桥站\t530
            ming tian zao shang\t明天早上\t3400
            ming tian zao shang jian\t明天早上见\t200
            quan guo ren min\t全国人民\t500
            wang luo ji shu yuan\t网络技术员\t1
            yi qi qu kan dian ying\t一起去看电影\t300
            """)
        let base = ["的", "是", "和", "还有", "朋友", "苹果", "车", "人", "吗"]
        let ambiguous = lexicon.continuations(after: "上海虹桥", baseline: base)
        #expect(ambiguous.prefix(2) == base.prefix(2))
        #expect(Set(ambiguous[2...3]) == ["站", "机场"])
        #expect(ambiguous.count == 9)
        #expect(lexicon.continuations(after: "明天早上", baseline: base).first == base.first)
        #expect(lexicon.continuations(after: "全国人", baseline: base).first == base.first)
        #expect(lexicon.continuations(after: "网络技术", baseline: base) == base)
        #expect(lexicon.continuations(after: "一起去看", baseline: base).first == "电影")
    }

    @Test func rankBeforeTruncatingAndRespectOptInMemory() throws {
        let engine = PinyinEngine(lexicon: try testLexicon("""
            zi ran yu yan chu li\t自然语言处理\t2600
            """))
        engine.continuationMemory = ContinuationMemory()
        engine.learningEnabled = true
        let context = "自然语言"
        for _ in 0..<2 { engine.recordContinuation(after: context, text: "理解") }
        let expected = engine.predictions(after: context, limit: 9)
        #expect(expected == ["理解", "处理"])
        for n in 0...9 {
            #expect(engine.predictions(after: context, limit: n) == Array(expected.prefix(n)))
        }
        engine.learningEnabled = false
        #expect(engine.predictions(after: context, limit: 1) == ["处理"])
    }

    @Test func readingsAreNotVotesAndAutomaticSuggestionsHaveBoundaries() throws {
        let lexicon = try testLexicon("""
            yin yue yi shu jia\t音乐艺术家\t180
            yin le yi shu jia\t音乐艺术家\t180
            yin yue yi shu jie\t音乐艺术节\t120
            zhong fu ci zhong fu ci\t重复词重复词\t600
            bu yi zi dong sha chu\t不宜自动杀出\t600
            hun he shu ru\t混合输入ABC\t600
            """)
        let base = ["的", "是", "好"]
        // Two readings of 家's compound do not turn a close tie into
        // a decisive twofold lead over the competing continuation.
        let row = lexicon.continuations(after: "音乐艺术", baseline: base)
        #expect(row.first == base.first)
        #expect(row.filter { $0 == "家" }.count == 1)
        #expect(row.contains("节"))
        for context in ["重复词", "不宜自动", "混合输入"] {
            #expect(lexicon.continuations(after: context, baseline: base) == base)
        }
    }
}
