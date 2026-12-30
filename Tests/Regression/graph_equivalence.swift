// Compile against the same Release modules used by keyboard-tool.
// d=.build/release
// xcrun swiftc -swift-version 6 -O -I "$d" "$d/KeyboardCore.o" "$d/KeyboardPinyin.o" \
//   Tests/Regression/graph_equivalence.swift -o build/weighted/graph_equivalence
// build/weighted/graph_equivalence build/v10/frozen
// Add -D TRACE when compiling two revisions to compare their full stdout.
//
// Synthetic inputs only. No host text, user dictionary, logs or learned data.
import Foundation
import KeyboardCore
import KeyboardPinyin

precondition(CommandLine.arguments.count == 2, "Pass a directory containing the frozen models")
let directory = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
let engine = PinyinEngine(lexicon: try Lexicon(url: directory.appending(path: "pinyin.kbd")))
let model = try AssociationModel(url: directory.appending(path: "contexts.kbl"))
engine.languageModel = model
engine.learningEnabled = false
precondition(engine.loadContextModel(in: directory), "Cannot load the context model")
guard let session = engine.makeIncrementalConverter() as? any ContextualIncrementalConverter else {
    fatalError("Missing incremental converter")
}

let codes = [
    "nihao", "xiangqu", "woxiang", "beijing", "wo", "xia", "shanghai", "jintian", "jintiandetianqi",
    "bjj", "jinttm", "zhegxiangm", "gzuo", "xq", "xuexi", "shurufa", "ck", "chif", "miao", "tian",
    "jv", "juan", "vv", "lv", "xian", "dshanghai", "woxqukdiany", "bu", "dai", "ma", "diama",
    "zho", "j", "w", "ai", "guo", "pingguo", "gongsi", "ks", "ch", "sh", "h", "hd"
]
let contexts = ["我想去", "今天", "", "现在", "写代码"]
let longContexts = [
    "明天上午要和同事一起乘坐高铁去北京参加技术交流会议",
    "周末我们打算去图书馆查阅有关中文输入法和拼音纠错的资料",
    "天气预报说明天上午开始降温记得提醒家里人出门带上外套",
    String(repeating: "今天要修改代码然后再进行测试", count: 5)
]
var state: UInt64 = 123
@MainActor func pick(_ limit: Int) -> Int {
    state = state &* 6364136223846793005 &+ 1
    return Int(state >> 16) % limit
}

var edits = 0, longEdits = 0, predictions = 0
@MainActor func compare(_ text: String, after prefix: String, deleting: Bool = false) {
    let fresh = engine.convert(text, preceding: prefix, afterDeletion: deleting)
    let cached = session.convert(text, preceding: prefix, afterDeletion: deleting)
    precondition(fresh.candidates == cached.candidates && fresh.markedText == cached.markedText
        && fresh.match == cached.match, "Mismatch at edit \(edits)")
    #if TRACE
    print(fresh.match, fresh.markedText, fresh.candidates.map {
        "\($0.consumed)/\($0.isSupplementary ? 1 : 0)/\($0.text)"
    }.joined(separator: "\t"))
    #endif
    edits += 1
    if prefix.utf8.count > 36 { longEdits += 1 }
}

for _ in 0..<350 {
    let text = (0...pick(5)).map { _ in codes[pick(codes.count)] }.joined()
    var current = ""
    var preceding = contexts[pick(contexts.count)]
    for letter in text + String(repeating: "-", count: pick(text.count)) {
        if letter == "-" { current.removeLast() } else { current.append(letter) }
        if pick(80) == 0 {
            current.insert("'", at: current.index(current.startIndex, offsetBy: pick(current.count)))
        }
        if pick(40) == 0 { preceding = ["最近", "我们", "天气"][pick(3)] }
        if pick(200) == 0 { engine.languageModel = model }
        if pick(90) == 0 {
            engine.personal = PersonalDictionary(pick(2) == 0 ? [("wo", "测试"), ("xi an", "专用")] : [])
        }
        compare(current, after: preceding, deleting: letter == "-")
    }
}

engine.personal = PersonalDictionary()
for paragraph in longContexts {
    session.reset()
    for n in 13...paragraph.count {
        let prefix = String(paragraph.prefix(n))
        session.resetSpelling()
        let expected = engine.predictions(after: prefix, limit: 9)
        precondition(expected == session.predictions(after: prefix, limit: 9),
                     "Mismatch at continuation \(predictions)")
        #if TRACE
        print(expected.joined(separator: "\t"))
        #endif
        predictions += 1
        for code in ["b", "bj", "bej", "js", "jsj", "shurufa", "shurufack"] {
            compare(code, after: prefix)
        }
    }
}
precondition(longEdits > 0 && predictions > 0)
print("edits\tlong_edits\tcontinuations\tmismatches")
print("\(edits)\t\(longEdits)\t\(predictions)\t0")
