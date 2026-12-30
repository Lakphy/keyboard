// Release replay. The only inputs are the frozen model, public dictionary
// and fixed strings below. No InputMethodKit, user files or event posting.
import Foundation
import KeyboardCore
import KeyboardPinyin
#if PERSONAL
import KeyboardEnglish
#endif

let args = CommandLine.arguments
precondition(args.count == 4 && ["off", "learned"].contains(args[2]))
let data = URL(filePath: args[1], directoryHint: .isDirectory)
let learned = args[2] == "learned"
let cycles = Int(args[3])!
precondition(cycles >= 0)
let scratch = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
defer { try? FileManager.default.removeItem(at: scratch) }
let lexicon = try Lexicon(url: data.appending(path: "pinyin.kbd"))
let model = try AssociationModel(url: data.appending(path: "contexts.kbl"))
let spelling = learned ? LearningStore(url: scratch.appending(path: "learned.json")) : nil
let engine = PinyinEngine(lexicon: lexicon, learning: spelling)
engine.languageModel = model
precondition(engine.loadContextModel(in: data) && engine.hasWordMixer)
engine.learningEnabled = learned
#if PERSONAL
let english = EnglishEngine(vocabulary: try String(contentsOfFile: "Data/english.txt", encoding: .utf8))
#endif

let phrases = [("今天打算去", "bj", "北京"), ("打开桌面上的", "wj", "文件"), ("我想去", "sh", "上海"),
               ("这个项目最近发布的", "bb", "版本"), ("我正在图书馆里面认真学习", "jsj", "计算机"),
               ("修改应用的输入法", "ck", "窗口"), ("开会后记得给客户发送", "yj", "邮件"),
               ("为了修复连接问题我们正在检查网络", "sz", "设置")]
let spellings = ["nihao", "kaixin", "jsj", "pingguogs", "beijingdx", "zhongwenshuruf",
                 "jintiantianqihenhao", "woxihuanchipingguo", "diama", "lvxing", "xi'an", "keyboard"]
if learned {
    // Match the random topic projection across revisions. Only test data.
    let project = scratch.appending(path: "topic-profiles.json")
    let identity = try Data(contentsOf: data.appending(path: "context.kbc"))[12..<28].map { String(format: "%02x", $0) }.joined()
    let seed: [String:Any] = ["version": 1, "model": identity, "profiles": [String:Any](),
                              "salt": "04B03A14-EEF3-4328-A398-A9A127330668"]
    try JSONSerialization.data(withJSONObject: seed).write(to: project)
    engine.continuationMemory = ContinuationMemory(url: scratch.appending(path: "continuations.json"))
    try engine.configureAdaptation(file: project, persist: true)
    #if PERSONAL
    try engine.configurePersonalization(directory: scratch, enabled: true, scenarios: true)
    engine.scenario = .development
    #endif
    let file = try FileHandle(forReadingFrom: URL(filePath: "Data/pinyin.tsv"))
    let buffer = try file.read(upToCount: 512 * 1024)!
    try file.close()
    var words = [String]()
    for line in String(decoding: buffer, as: UTF8.self).split(separator: "\n") {
        let f = line.split(separator: "\t")
        guard f.count == 3, f[1].utf16.count == 2,
              f[1].unicodeScalars.allSatisfy({ (0x4e00..<0xa000).contains($0.value) }) else { continue }
        let word = String(f[1])
        if !words.contains(word) { words.append(word) }
        if words.count == 360 { break }
    }
    precondition(words.count == 360)
    for (i, word) in words.enumerated() {
        let prefix = "刚才说到" + words[(i + 1) % words.count] + words[(i + 2) % words.count]
        for _ in 0..<2 { _ = engine.learnConfirmed(input: nil, text: word, after: prefix) }
    }
    for (prefix, code, word) in phrases {
        _ = engine.learnConfirmed(input: code, text: word, after: prefix)
    }
    spelling?.flush()
    engine.continuationMemory?.flush()
    engine.flushAdaptation()
    #if PERSONAL
    engine.flushPersonalization()
    #endif
}
guard let session = engine.makeIncrementalConverter() as? any ContextualIncrementalConverter else { fatalError() }
func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
func inspect(_ row: Conversion) {
    print(row.match, row.markedText, row.candidates.map { "\($0.consumed)/\($0.isSupplementary ? 1 : 0)/\($0.text)" }.joined(separator: "\t"))
}
var total = 0
var times = [String:[UInt64]]()
@MainActor func record(_ operation: String, _ duration: UInt64, _ pass: Int) {
    if pass > 0 { times[operation, default: []].append(duration) }
}
for pass in -2...cycles {
    for (i, code) in spellings.enumerated() {
        session.reset()
        let prefix = i.isMultiple(of: 3) ? "" : phrases[i % phrases.count].0
        var input = ""
        for c in code + "---" {
            let deleting = c == "-"
            if deleting {
                if input.count <= 1 { break }
                input.removeLast()
            } else { input.append(c) }
            let t = now()
            let row = session.convert(input, preceding: prefix, afterDeletion: deleting)
            let elapsed = now() - t
            record(deleting ? "backspace" : "letters", elapsed, pass)
            total += row.candidates.count
            if cycles == 0 { inspect(row) }
            #if PERSONAL
            let start = now()
            let mixed = english.mixing(input: input, primary: row)
            record("english", now() - start, pass)
            total += mixed.candidates.count
            if cycles == 0 { inspect(mixed) }
            #endif
        }
    }
    for (prefix, code, _) in phrases {
        let start = now()
        let row = engine.convert(code, preceding: prefix, afterDeletion: false)
        record("initials", now() - start, pass)
        total += row.candidates.count
        if cycles == 0 { inspect(row) }
        let t = now()
        let words = engine.predictions(after: prefix, limit: 9)
        record("prediction", now() - t, pass)
        total += words.count
        if cycles == 0 { print(words.joined(separator: "\t")) }
    }
}
// Keep mutations out of conversion samples and exercise typed feedback.
if learned {
    for pass in -2...cycles {
        for (prefix, code, word) in phrases {
            let start = now()
            let receipt = engine.learnConfirmed(input: code, text: word, after: prefix)
            record("learn", now() - start, pass)
            total += receipt == nil ? 0 : 1
        }
    }
    spelling?.flush()
    engine.continuationMemory?.flush()
    engine.flushAdaptation()
    #if PERSONAL
    engine.flushPersonalization()
    #endif
}
precondition(total > 0)
for name in times.keys.sorted() {
    for ns in times[name]! { print(name, ns, separator: "\t") }
}
