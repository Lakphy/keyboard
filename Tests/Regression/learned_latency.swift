// Compile separately against each frozen Release pair of KeyboardCore and
// KeyboardPinyin modules. The only training input is the public dictionary.
import Foundation
import KeyboardCore
import KeyboardPinyin

let args = CommandLine.arguments
precondition(args.count == 3)
let data = URL(filePath: args[1], directoryHint: .isDirectory)
let temporary = URL.temporaryDirectory.appending(path: UUID().uuidString)
try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
defer { try? FileManager.default.removeItem(at: temporary) }
let lexicon = try Lexicon(url: data.appending(path: "pinyin.kbd"))
let language = try AssociationModel(url: data.appending(path: "contexts.kbl"))
let phrases = [("今天打算去", "bj"), ("打开桌面上的", "wj"), ("我想去", "sh"),
               ("这个项目最近发布的", "bb"), ("我正在图书馆里面认真学习", "jsj"),
               ("修改应用的输入法", "ck"), ("开会后记得给客户发送", "yj"),
               ("为了修复连接问题我们正在检查网络", "sz")]
func start() throws -> PinyinEngine {
    let e = PinyinEngine(lexicon: lexicon)
    e.languageModel = language
    precondition(e.loadContextModel(in: data))
    e.continuationMemory = ContinuationMemory(url: temporary.appending(path: "continuations.json"))
    try e.configureAdaptation(file: temporary.appending(path: "topic-profiles.json"), persist: true)
    e.learningEnabled = true
    return e
}
var words = [String]()
let stream = try FileHandle(forReadingFrom: URL(filePath: args[2]))
let buffer = try stream.read(upToCount: 512 * 1024)!
try stream.close()
for line in String(decoding: buffer, as: UTF8.self).split(separator: "\n") {
    let fields = line.split(separator: "\t")
    guard fields.count == 3, fields[1].utf16.count == 2,
          fields[1].unicodeScalars.allSatisfy({ (0x4e00..<0xa000).contains($0.value) }) else { continue }
    let word = String(fields[1])
    if !words.contains(word) { words.append(word) }
    if words.count == 360 { break }
}
precondition(words.count == 360)
do {
    let e = try start()
    for (i, word) in words.enumerated() {
        let left = "刚才说到" + words[(i + 1) % words.count] + words[(i + 2) % words.count]
        for _ in 0..<2 { _ = e.learnConfirmed(input: nil, text: word, after: left) }
    }
    e.continuationMemory?.flush()
    e.flushAdaptation()
}
let engine = try start()
for name in ["topic-profiles.json", "continuations.json"] {
    precondition(FileManager.default.fileExists(atPath: temporary.appending(path: name).path))
}
var checksum = 0
for task in ["initials", "next", "commit"] {
    var times = [UInt64]()
    for pass in 0...200 {
        for (i, pair) in phrases.enumerated() {
            let start = DispatchTime.now().uptimeNanoseconds
            if task == "initials" {
                checksum += engine.convert(pair.1, preceding: pair.0, afterDeletion: false).candidates.count
            } else if task == "next" {
                checksum += engine.predictions(after: pair.0, limit: 9).count
            } else {
                let receipt = engine.learnConfirmed(input: nil, text: words[(pass * 8 + i) % words.count], after: pair.0)
                checksum += receipt == nil ? 0 : 1
            }
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            if pass > 0 { times.append(elapsed) }
        }
    }
    times.sort()
    precondition(checksum > 0 && times.count == 1600)
    print(([task, String(times.count)] + [799,1519,1583].map { String(Double(times[$0])/1000) }).joined(separator: "\t"))
}
engine.continuationMemory?.flush()
engine.flushAdaptation()
