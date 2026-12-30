// One process per session ordinal. Each author has independent
// stores under a disposable evaluation directory, never the user's paths.
import Foundation
import KeyboardCore
import KeyboardPinyin

let args = CommandLine.arguments
precondition(args.count == 4)
let model = URL(filePath: args[1], directoryHint: .isDirectory)
let scratch = URL(filePath: args[2], directoryHint: .isDirectory)
let ordinal = Int(args[3])!
let lexicon = try Lexicon(url: model.appending(path: "pinyin.kbd"))
let language = try AssociationModel(url: model.appending(path: "contexts.kbl"))
let engines = (0..<4).map { mode -> PinyinEngine in
    let engine = PinyinEngine(lexicon: lexicon)
    engine.languageModel = language
    precondition(engine.loadContextModel(in: model) && engine.hasContinuationScorer)
    engine.learningEnabled = mode != 0
    return engine
}

func flush(_ engines: [PinyinEngine]) {
    for engine in engines.dropFirst() {
        engine.continuationMemory?.flush()
        engine.flushAdaptation()
    }
}

var last = -1
var profiles = 0, incoming = 0, topics = 0, coldMismatch = 0
while let line = readLine() {
    let fields = line.split(separator: "\t").map(String.init)
    precondition(fields.count == 4)
    let author = Int(fields[0])!
    let first = author != last
    if first {
        precondition(author > last)
        flush(engines)
        last = author
        profiles += 1
        for mode in 1...3 {
            let name = mode == 3 ? "3-\(author)-\(ordinal)" : "\(mode)-\(author)"
            let root = scratch.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let file = root.appending(path: "continuations.json")
            let topic = root.appending(path: "topic-profiles.json")
            if FileManager.default.fileExists(atPath: file.path) { incoming += 1 }
            if FileManager.default.fileExists(atPath: topic.path) {
                precondition(mode >= 2)
                topics += 1
            }
            let engine = engines[mode]
            engine.continuationMemory = ContinuationMemory(url: file)
            try engine.configureAdaptation(file: topic, persist: mode >= 2)
        }
    }

    let context = fields[1], code = fields[2]
    let next = engines.map { Array($0.predictions(after: context, limit: 9).prefix(9)) }
    let initials = engines.map {
        Array($0.convert(code, preceding: context, afterDeletion: false).candidates.prefix(9))
    }
    if first && ordinal == 0 {
        if next.contains(where: { $0 != next[0] }) { coldMismatch += 1 }
        if initials.contains(where: { $0 != initials[0] }) { coldMismatch += 1 }
    }
    let target = fields[3]
    let ranks = next.map { $0.firstIndex(of: target).map { $0 + 1 } ?? 0 }
    let typed = initials.map { row in
        row.firstIndex { $0.text == target && $0.consumed == code.utf8.count }.map { $0 + 1 } ?? 0
    }
    print((ranks + typed).map(String.init).joined(separator: "\t"))
    // Never feed a target twice even though both prediction tasks have labels.
    engines[1].recordContinuation(after: context, text: target)
    for engine in engines[2...] {
        _ = engine.learnConfirmed(input: nil, text: target, after: context)
    }
}
flush(engines)
print([profiles, incoming, topics, coldMismatch].map(String.init).joined(separator: "\t"))
