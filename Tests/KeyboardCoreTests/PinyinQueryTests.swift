import KeyboardPinyin
import Testing

@Test func candidateDeduplicationPreservesFirstSpelling() throws {
    let engine = try PinyinEngine(lexicon: testLexicon("""
        qi\t豈\t1200
        qi\t㐀\t200
        qi\t\u{9FFF}\t100
        """))
    engine.personal = PersonalDictionary([
        ("qi", "\u{F900}"), ("qi", "\u{2F800}"), ("qi", "丽"),
        ("qi", "豈A"), ("qi", "豈"), ("qi", "é"), ("qi", "e\u{301}")
    ])
    let words = engine.convert("qi").candidates.map(\.text)
    #expect(words == ["豈", "丽", "豈A", "é", "㐀", "\u{9FFF}"])
    #expect(words.first?.unicodeScalars.first?.value == 0xF900)
    #expect(words.dropFirst().first?.unicodeScalars.first?.value == 0x2F800)
}

@Test func personalSuffixLookupHonorsBoundariesAndReplacement() throws {
    let engine = try PinyinEngine(lexicon: testLexicon())
    let longest = String(repeating: "a", count: 64)
    engine.personal = PersonalDictionary([
        ("xian", "闲"), ("xi an", "溪岸"), (longest, "最长")
    ])
    #expect(engine.convert("nixian").candidates.first?.text == "你闲")
    #expect(engine.convert("nixi'an").candidates.first?.text == "你溪岸")
    #expect(engine.convert("xa").candidates.first?.text == "溪岸")
    #expect(engine.convert(longest).candidates.first?.consumed == 64)
    #expect(engine.convert(longest).candidates.first?.text == "最长")
    engine.personal = PersonalDictionary()
    #expect(engine.convert("nixian").candidates.first?.text == "你先")
    #expect(engine.convert("nixi'an").candidates.first?.text == "你西安")
    #expect(engine.convert(longest).candidates.isEmpty)
}
