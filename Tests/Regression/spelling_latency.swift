// Compile against each version's Release KeyboardCore and KeyboardPinyin.
// Measure exactly the same per-client composition calls (no panel or IMK).
import Foundation
import KeyboardCore
import KeyboardPinyin

let directory = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
let engine = PinyinEngine(lexicon: try Lexicon(url: directory.appending(path: "pinyin.kbd")))
engine.languageModel = try AssociationModel(url: directory.appending(path: "contexts.kbl"))
#if CONTEXT_MODEL
precondition(engine.loadContextModel(in: directory))
#endif
let session = Composition(engine: engine)
var examples = [
    ("short", "我在学习", "jsj"), ("short", "我想去", "shai"), ("short", "想去", "bej"),
    ("short", "这个项目使用", "rgzn"), ("short", "今天准备去", "tsg"), ("short", "打开", "wj"),
    ("short", "我需要修改", "dm"), ("short", "明天下午", "kh"),
    ("sentence", "", "beijingjintiandetianqihenhao"), ("sentence", "", "woxihuanchipingguo"),
    ("sentence", "", "jintiantianqihenhao"), ("sentence", "", "zhongwenpinyin"),
    ("mixed", "", "shurufack"), ("mixed", "", "woxqukdiany"), ("mixed", "", "zhegxiangmhenh"),
    ("mixed", "你说", "pingguogs"), ("mixed", "我觉得", "zhongwenpy"),
    ("correction", "这是", "diama"), ("correction", "点击", "shurufa"), ("correction", "", "xi'an")
]
#if LONG_TRIAL
examples += [
    ("long", "我们准备周末坐高铁一起从上海出发前往", "bj"),
    ("long", "今天想在家里把桌面上的文件整理一下打开", "wj"),
    ("long", "等这次程序开发工作全部完成就合并代码然后", "cs"),
    ("long", "准备在学习完软件工程之后继续学习新的", "jsj"),
    ("long", "我刚刚订好了晚上去电影院看电影的票准备", "cf"),
    ("long", "我们在学校附近找了一家新的餐厅准备一起吃", "wf")
]
#endif
var durations = [String: [UInt64]]()
var total = 0
for pass in 0...50 {
    for (kind, context, code) in examples {
        session.reset()
        #if LONG_TRIAL && !CONTEXT_MODEL
        session.context = String(context.suffix(12))
        #else
        session.context = context
        #endif
        let keys = code.map(InputKey.character) + [.backspace, .character(code.last!)]
        for key in keys {
            let start = DispatchTime.now().uptimeNanoseconds
            _ = session.handle(key)
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            total += session.candidates.count
            if pass > 0 {
                durations[kind, default: []].append(elapsed)
                if kind != "long" { durations["all", default: []].append(elapsed) }
            }
        }
    }
}
precondition(total > 0)
for kind in durations.keys.sorted() {
    let values = durations[kind]!.sorted()
    let timings = [50, 95, 99].map { String(format: "%.2f", Double(values[values.count * $0 / 100]) / 1000) }
    print(([kind, String(values.count)] + timings).joined(separator: "\t"))
}
