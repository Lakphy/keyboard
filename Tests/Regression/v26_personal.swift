// Compiled by v26_personal.py once per revision. Process lifetime = one
// session ordinal. Only the designated temporary directory persists between runs.
import Foundation
import KeyboardCore
import KeyboardPinyin

let args = CommandLine.arguments
let model = URL(filePath: args[1], directoryHint: .isDirectory)
let root = URL(filePath: args[2], directoryHint: .isDirectory)
let typed = args[3] == "typed"
let lexicon = try Lexicon(url: model.appending(path: "pinyin.kbd"))
let language = try AssociationModel(url: model.appending(path: "contexts.kbl"))
var engine: PinyinEngine!
var spelling: LearningStore?
var last = -1

@MainActor func flush() {
    guard let engine else { return }
    spelling?.flush()
    engine.continuationMemory?.flush()
    engine.flushAdaptation()
    #if PERSONAL
    engine.flushPersonalization()
    #endif
}
func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
while let line = readLine() {
    let fields = line.split(separator: "\t").map(String.init)
    let author = Int(fields[0])!
    if author != last {
        precondition(author > last)
        flush()
        last = author
        let directory = root.appending(path: "2-\(author)", directoryHint: .isDirectory)
        spelling = typed ? LearningStore(url: directory.appending(path: "learned.json")) : nil
        engine = PinyinEngine(lexicon: lexicon, learning: spelling)
        engine.languageModel = language
        precondition(engine.loadContextModel(in: model))
        engine.continuationMemory = ContinuationMemory(url: directory.appending(path: "continuations.json"))
        try engine.configureAdaptation(file: directory.appending(path: "topic-profiles.json"), persist: true)
        #if PERSONAL
        try engine.configurePersonalization(directory: directory, enabled: true, scenarios: false)
        #endif
        engine.learningEnabled = true
    }
    let context = fields[1], code = fields[2]
    let start = now()
    let words = engine.predictions(after: context, limit: 9)
    let predicted = now()
    let row = engine.convert(code, preceding: context, afterDeletion: false).candidates.prefix(9)
    let decoded = now()
    let target = fields[3]
    let next = words.firstIndex(of: target).map { $0 + 1 } ?? 0
    let rank = row.firstIndex { $0.text == target && $0.consumed == code.utf8.count }.map { $0 + 1 } ?? 0
    // Simulated explicit feedback only for a visible, complete initials choice.
    let accepted = typed && code.utf8.count > 1 && rank > 0 && !row[rank - 1].isSupplementary
    let begin = now()
    #if PERSONAL
    let rejected = accepted && rank > 1 && !row[0].isSupplementary && row[0].consumed == code.utf8.count
        ? row[0].text : nil
    _ = engine.learnConfirmed(input: accepted ? code : nil, text: target, after: context, rejected: rejected)
    #else
    _ = engine.learnConfirmed(input: accepted ? code : nil, text: target, after: context)
    #endif
    let end = now()
    print(next, rank, predicted - start, decoded - predicted, end - begin)
}
flush()
