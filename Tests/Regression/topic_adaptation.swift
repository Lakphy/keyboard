// Controlled profile isolation. The requested preference is intentionally the
// second same-length word. No persistent store, host, or private text is read.
import Foundation
import KeyboardCore
import KeyboardPinyin

let directory = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
let engine = PinyinEngine(lexicon: try Lexicon(url: directory.appending(path: "pinyin.kbd")))
engine.languageModel = try AssociationModel(url: directory.appending(path: "contexts.kbl"))
precondition(engine.loadContextModel(in: directory))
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
@MainActor func row(_ context: String, _ code: String) -> [Candidate] {
    let value = engine.convert(code, preceding: context, afterDeletion: false)
    return value.match == .abbreviated ? Array(value.candidates.prefix(9)) : []
}
var eligible = 0, twice = 0, once = 0, similarBefore = 0, similarAfter = 0
var unrelated = 0, reversed = 0, disabled = 0
for (text, code) in inputs {
    let before = row(text, code)
    guard before.count > 1,
          before.prefix(2).allSatisfy({ !$0.isSupplementary && $0.consumed == code.count }),
          before[0].text.count >= 2, before[1].text.count == before[0].text.count else { continue }
    let preferred = before[1].text
    let shifted = "刚才" + text.dropFirst(2)
    let other = "朋友约我下班之后逛街买水果"
    let original = row(other, code)
    if row(shifted, code).first?.text == preferred { similarBefore += 1 }
    eligible += 1
    engine.learningEnabled = true
    _ = engine.learnConfirmed(input: nil, text: preferred, after: text)
    if row(text, code).first?.text == preferred { once += 1 }
    let undo = engine.learnConfirmed(input: nil, text: preferred, after: text)
    if row(text, code).first?.text == preferred { twice += 1 }
    if row(shifted, code).first?.text == preferred { similarAfter += 1 }
    if row(other, code) != original { unrelated += 1 }
    undo?()
    if row(text, code) == before { reversed += 1 }
    _ = engine.learnConfirmed(input: nil, text: preferred, after: text)
    engine.learningEnabled = false
    if row(text, code) == before { disabled += 1 }
}
print("inputs\teligible\tonce\ttwice\tsimilar_before\tsimilar_after\tunrelated_changed\tundo_restored\tdisabled_restored")
print([inputs.count, eligible, once, twice, similarBefore, similarAfter, unrelated, reversed, disabled]
    .map(String.init).joined(separator: "\t"))
precondition(eligible > 0 && reversed == eligible && disabled == eligible)
