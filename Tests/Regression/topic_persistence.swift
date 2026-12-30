// Repeat the controlled v10 preference experiment across a process restart.
// Run as a compiled executable with the app's public model directory as argv[1].
// Each synthetic preference has its own freshly salted temporary store. No
// ordinary learning store or continuation file participates in this test.
import Foundation
import KeyboardCore
import KeyboardPinyin

let arguments = CommandLine.arguments
precondition(arguments.count == 2 || arguments.count == 3)
let directory = URL(filePath: arguments[1], directoryHint: .isDirectory)
let lexicon = try Lexicon(url: directory.appending(path: "pinyin.kbd"))
let language = try AssociationModel(url: directory.appending(path: "contexts.kbl"))
let baseline = PinyinEngine(lexicon: lexicon)
let personal = PinyinEngine(lexicon: lexicon)
for engine in [baseline, personal] {
    engine.languageModel = language
    precondition(engine.loadContextModel(in: directory))
}
personal.learningEnabled = true
let inputs = [
    ("我们计划出差的时候乘坐飞机去", "bj"), ("安排团队明天下午一起", "kh"),
    ("请帮我修改这段程序的", "dm"), ("桌面壁纸需要更换一个新的", "bj"),
    ("用户反馈产品需要重新", "sj"), ("打开设备准备配对", "ly"),
    ("把刚刚编辑过的文档点击", "bc"), ("请把账户登录需要的", "mm"),
    ("今天我们准备一起出门看", "dy"), ("我最近正在自学数据分析和", "js"),
    ("下个季度计划优化硬件", "xn"), ("合并这个版本之前需要先", "cs"),
    ("新入职的同事负责维护", "fwq"), ("朋友建议去市中心的", "tsg"),
    ("明天请提前给客户发送", "yj"), ("程序员负责更新产品的", "bb")
]
func row(_ engine: PinyinEngine, _ context: String, _ code: String) -> [Candidate] {
    let conversion = engine.convert(code, preceding: context, afterDeletion: false)
    return conversion.match == .abbreviated ? Array(conversion.candidates.prefix(9)) : []
}

let rounds = 8
let training = arguments.count == 2
let id = training ? UUID().uuidString : arguments[2]
precondition(UUID(uuidString: id)?.uuidString == id)
let tmp = FileManager.default.temporaryDirectory.appending(path: "keyboard-synthetic-" + id)
if training {
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: false,
                                           attributes: [.posixPermissions: 0o700])
}
defer { if training { try? FileManager.default.removeItem(at: tmp) } }
var eligible = 0, same = 0, beforeShift = 0, afterShift = 0, drift = 0
for seed in 0..<rounds {
    for (i, (text, code)) in inputs.enumerated() {
        let original = row(baseline, text, code)
        guard original.count >= 2, original[0].text.count >= 2,
              original[0].text.count == original[1].text.count,
              original.prefix(2).allSatisfy({ !$0.isSupplementary && $0.consumed == code.count }) else { continue }
        let chosen = original[1].text
        let file = tmp.appending(path: "\(seed)-\(i).json")
        try personal.configureAdaptation(file: file, persist: true)
        if training {
            for _ in 0..<2 { _ = personal.learnConfirmed(input: nil, text: chosen, after: text) }
            personal.flushAdaptation()
            precondition(FileManager.default.fileExists(atPath: file.path))
            continue
        }
        eligible += 1
        if row(personal, text, code).first?.text == chosen { same += 1 }
        let shifted = "刚才" + text.dropFirst(2)
        if row(baseline, shifted, code).first?.text == chosen { beforeShift += 1 }
        if row(personal, shifted, code).first?.text == chosen { afterShift += 1 }
        let unrelated = "朋友约我下班之后逛街买水果"
        if row(personal, unrelated, code) != row(baseline, unrelated, code) { drift += 1 }
    }
}
if training {
    let evaluator = Process()
    evaluator.executableURL = URL(filePath: arguments[0])
    evaluator.arguments = [directory.path, id]
    try evaluator.run()
    evaluator.waitUntilExit()
    precondition(evaluator.terminationStatus == 0)
} else {
    print("cases\trounds\teligible\trestart_promoted\tnear_base\tnear_promoted\tunrelated_changed")
    print([inputs.count, rounds, eligible, same, beforeShift, afterShift, drift].map(String.init).joined(separator: "\t"))
    precondition(eligible > 0 && same == eligible)
}
