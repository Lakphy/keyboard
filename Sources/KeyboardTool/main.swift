import Foundation
import KeyboardDiagnostics
import KeyboardPinyin

let args = CommandLine.arguments
guard args.count >= 3 else {
    print("keyboard-tool build <dictionary.tsv> <index> | query <index> <pinyin>… | associate <index> [model] | check-correction <index> <model> | replay-next <index> <model> | replay-adaptation <index> <model> | bench <index> | bench-context <index> | bench-next <index> | bench-personal <index> | diagnostics summary|json")
    exit(2)
}
func openEngine() throws -> PinyinEngine {
    let index = URL(filePath: args[2])
    let engine = PinyinEngine(lexicon: try Lexicon(url: index))
    if ["associate", "replay-next", "replay-adaptation", "check-correction"].contains(args[1]), args.count == 4 {
        do { engine.languageModel = try AssociationModel(url: URL(filePath: args[3])) }
        catch {
            FileHandle.standardError.write(Data("无法读取指定的联想模型。\n".utf8))
            exit(1)
        }
    } else {
        let model = index.deletingLastPathComponent().appending(path: "contexts.kbl")
        if FileManager.default.fileExists(atPath: model.path) {
            engine.languageModel = try? AssociationModel(url: model)
        }
    }
    if engine.languageModel != nil {
        let source = args.count == 4 && ["associate", "replay-next", "replay-adaptation", "check-correction"].contains(args[1])
            ? URL(filePath: args[3]) : index
        engine.loadContextModel(in: source.deletingLastPathComponent())
    }
    return engine
}
switch args[1] {
case "diagnostics" where args.count == 3 && ["summary", "json"].contains(args[2]):
    let directory = URL.applicationSupportDirectory.appending(path: "keyboard", directoryHint: .isDirectory)
    do {
        let report = try UsageJournal(directory: directory).report()
        if args[2] == "summary" { print(report.summary) }
        else { FileHandle.standardOutput.write(try report.json() + Data([10])) }
    } catch {
        FileHandle.standardError.write(Data("无法读取使用统计，请在 keyboard 设置中检查诊断数据。\n".utf8))
        exit(1)
    }
case "build" where args.count == 4:
    try Lexicon.build(tsv: String(contentsOfFile: args[2], encoding: .utf8), to: URL(filePath: args[3]))
    print("已生成 \(try Lexicon(url: URL(filePath: args[3])).count) 条词条的索引。")
case "query":
    let engine = try openEngine()
    for code in args.dropFirst(3) {
        let conversion = engine.convert(code)
        let words = conversion.candidates.prefix(10).map { $0.text }.joined(separator: " ")
        print("\(code)  [\(conversion.markedText)]  \(words)")
    }
case "replay-next" where args.count == 4, "replay-adaptation" where args.count == 4:
    // Prequential evaluation. Each contiguous profile starts with an empty
    // memory. Score before observing the commit and never touch user files.
    let engine = try openEngine()
    engine.learningEnabled = true
    var previous: String?
    let encoder = JSONEncoder()
    while let line = readLine() {
        let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard columns.count == 3, !columns[0].isEmpty else { exit(2) }
        let profile = String(columns[0])
        if previous != profile {
            engine.continuationMemory = ContinuationMemory()
            previous = profile
        }
        let context = String(columns[1])
        let words = engine.predictions(after: context, limit: 9)
        print(String(decoding: try encoder.encode(words), as: UTF8.self))
        if args[1] == "replay-adaptation" {
            _ = engine.learnConfirmed(input: nil, text: String(columns[2]), after: context)
        } else {
            engine.recordContinuation(after: context, text: String(columns[2]))
        }
    }
case "check-correction" where args.count == 4:
    // Paired, stateless comparisons. A partial candidate keeps its slot but
    // cannot score as a successful one-step commit of the whole spelling.
    let engine = try openEngine()
    let encoder = JSONEncoder()
    while let line = readLine() {
        let pair = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard pair.count == 2, !pair[1].isEmpty, pair[1] != "-" else { exit(2) }
        let history = pair[0] == "-" ? "" : String(pair[0])
        let input = String(pair[1])
        let rows = [false, true].map { enabled in
            engine.correctionEnabled = enabled
            return engine.convert(input, preceding: history, afterDeletion: false).candidates.prefix(9)
                .map { $0.consumed == input.utf8.count ? $0.text : "" }
        }
        print(String(decoding: try encoder.encode(rows), as: UTF8.self))
    }
case "associate" where (3...4).contains(args.count):
    let engine = try openEngine()
    let encoder = JSONEncoder()
    while let line = readLine() {
        let pair = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard pair.count == 2 else { exit(2) }
        let history = pair[0] == "-" ? "" : String(pair[0])
        let words = pair[1] == "-" ? engine.predictions(after: history, limit: 9)
            : engine.convert(String(pair[1]), preceding: history, afterDeletion: false).candidates.prefix(9).map(\.text)
        print(String(decoding: try encoder.encode(words), as: UTF8.self))
    }
case "bench", "bench-context", "bench-next", "bench-personal":
    let start = DispatchTime.now().uptimeNanoseconds
    let engine = try openEngine()
    print("索引打开耗时 \(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6) ms")
    let examples = ["nihao", "shurufa", "kaixin", "xi'an", "jsj", "pingguogs", "woxihuanchipingguo",
                    "jintiantianqihenhao", "zhongwenpinyin", "beijingjintiandetianqihenhao"]
    let queries = examples.flatMap { word in (1...word.count).map { String(word.prefix($0)) } }
    let contexts = ["谢谢", "明天", "我们", "我想", "打开", "今天下午", "天气", "机器", "突然", "学习"]
    let contextual = args[1] == "bench-context"
    let personal = args[1] == "bench-personal"
    let nextOnly = args[1] == "bench-next" || personal
    let samples = contexts + ["去吃饭", "你喜欢", "我们明天", "每个人", "可以帮我", "看到", "似乎", "刚刚到家",
                              "辛苦", "工作", "我觉得", "想知道", "我们一起", "到时候", "输入", "他告诉我"]
    if personal {
        engine.learningEnabled = true
        engine.continuationMemory = ContinuationMemory()
        // Fill most of the cache with unrelated, unique synthetic histories.
        for offset in 0..<600 {
            let suffix = String(Unicode.Scalar(0x4e00 + offset)!)
            engine.recordContinuation(after: "测试" + suffix, text: "联想")
        }
        for (i, history) in samples.enumerated() where i.isMultiple(of: 2) {
            engine.recordContinuation(after: history, text: "讨论")
        }
    }
    var times = [UInt64]()
    var total = 0
    for _ in 0..<40 {
        for (i, code) in queries.enumerated() {
            let t = DispatchTime.now().uptimeNanoseconds
            if nextOnly {
                total += engine.predictions(after: samples[i % samples.count], limit: 9).count
            } else if contextual {
                let history = contexts[i % contexts.count]
                total += engine.convert(code, preceding: history, afterDeletion: false).candidates.count
                total += engine.predictions(after: history, limit: 9).count
            } else {
                total += engine.convert(code).candidates.count
            }
            times.append(DispatchTime.now().uptimeNanoseconds - t)
        }
    }
    times.sort()
    func ms(_ percentage: Int) -> String {
        String(format: nextOnly ? "%.5f" : "%.3f", Double(times[times.count * percentage / 100]) / 1e6)
    }
    print("\(times.count) 次查询，\(total) 个候选。P50 \(ms(50)) ms，P95 \(ms(95)) ms，P99 \(ms(99)) ms")
default: exit(2)
}
