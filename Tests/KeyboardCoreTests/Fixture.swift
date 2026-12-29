import Foundation
import KeyboardCore
import KeyboardPinyin
import Testing

// Keep the aliases, frequencies and homophones independent of the shipping data.
func testLexicon(_ tsv: String = """
    ni\t你\t900
    ni\t拟\t800
    ni\t泥\t700
    ni\t妮\t600
    ni\t尼\t500
    hao\t好\t700
    hao\t号\t600
    ni hao\t你好\t1400
    shi jie\t世界\t500
    xian\t先\t1200
    xi an\t西安\t100
    xi\t西\t500
    an\t安\t500
    ji suan ji\t计算机\t700
    ping guo gong si\t苹果公司\t100
    lv\t绿\t100
    """) throws -> Lexicon {
    let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try Lexicon.build(tsv: tsv, to: url)
    return try Lexicon(url: url)
}

extension Composition {
    func type(_ code: String) {
        for c in code {
            #expect(handle(.character(c)) == .refresh)
        }
    }

    func select(_ text: String) throws -> InputResult {
        let index = try #require(candidates.firstIndex { $0.text == text })
        return handle(.select(index))
    }
}
