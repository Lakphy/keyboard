import Foundation
import KeyboardPinyin

let args = CommandLine.arguments
guard args.count >= 3 else {
    print("keyboard-tool build <dictionary.tsv> <index> | query <index> <pinyin>… | bench <index>")
    exit(2)
}
switch args[1] {
case "build" where args.count == 4:
    try Lexicon.build(tsv: String(contentsOfFile: args[2], encoding: .utf8), to: URL(filePath: args[3]))
    print("已生成 \(try Lexicon(url: URL(filePath: args[3])).count) 条词条的索引。")
case "query":
    let engine = PinyinEngine(lexicon: try Lexicon(url: URL(filePath: args[2])))
    for code in args.dropFirst(3) {
        let conversion = engine.convert(code)
        let words = conversion.candidates.prefix(10).map { $0.text }.joined(separator: " ")
        print("\(code)  [\(conversion.markedText)]  \(words)")
    }
case "bench":
    let start = DispatchTime.now().uptimeNanoseconds
    let lexicon = try Lexicon(url: URL(filePath: args[2]))
    let engine = PinyinEngine(lexicon: lexicon)
    print("\(lexicon.count) 条，索引打开耗时 \(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6) ms")
    let examples = ["nihao", "shurufa", "kaixin", "xi'an", "jsj", "pingguogs", "woxihuanchipingguo",
                    "jintiantianqihenhao", "zhongwenpinyin", "beijingjintiandetianqihenhao"]
    let queries = examples.flatMap { word in (1...word.count).map { String(word.prefix($0)) } }
    var times = [UInt64]()
    var total = 0
    for _ in 0..<40 {
        for code in queries {
            let t = DispatchTime.now().uptimeNanoseconds
            total += engine.convert(code).candidates.count
            times.append(DispatchTime.now().uptimeNanoseconds - t)
        }
    }
    times.sort()
    func ms(_ percentage: Int) -> String {
        String(format: "%.3f", Double(times[times.count * percentage / 100]) / 1e6)
    }
    print("\(times.count) 次查询，\(total) 个候选。P50 \(ms(50)) ms，P95 \(ms(95)) ms，P99 \(ms(99)) ms")
default: exit(2)
}
