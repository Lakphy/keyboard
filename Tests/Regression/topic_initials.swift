// Supplemental in-memory replay. STDIN contains public DuConv tasks;
// only ranks and comparison flags travel back to the Python aggregator.
import Foundation
import KeyboardCore
import KeyboardPinyin

precondition(CommandLine.arguments.count == 2)
let directory = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
let lexicon = try Lexicon(url: directory.appending(path: "pinyin.kbd"))
let language = try AssociationModel(url: directory.appending(path: "contexts.kbl"))
let engines = (0..<3).map { mode -> PinyinEngine in
    let engine = PinyinEngine(lexicon: lexicon)
    engine.languageModel = language
    precondition(engine.loadContextModel(in: directory))
    engine.learningEnabled = mode != 0
    return engine
}
var profile = ""
while let line = readLine() {
    let fields = line.split(separator: "\t").map(String.init)
    precondition(fields.count == 4)
    let (role, context, code, target) = (fields[0], fields[1], fields[2], fields[3])
    let first = role != profile
    if first {
        profile = role
        // Replacing memory resets both online learners in PinyinEngine.
        for engine in engines.dropFirst() { engine.continuationMemory = ContinuationMemory() }
    }
    let menus = engines.map {
        Array($0.convert(code, preceding: context, afterDeletion: false).candidates.prefix(9))
    }
    precondition(!first || (menus[0] == menus[1] && menus[1] == menus[2]))
    let ranks = menus.map { menu in
        menu.firstIndex { $0.consumed == code.utf8.count && $0.text == target }.map { $0 + 1 } ?? 0
    }
    let changes = [(0, 1), (1, 2), (0, 2)].map { menus[$0.0] == menus[$0.1] ? 0 : 1 }
    print((ranks + changes).map(String.init).joined(separator: "\t"))

    // All three menus precede confirmation, including when the word was absent.
    engines[1].recordContinuation(after: context, text: target)
    _ = engines[2].learnConfirmed(input: nil, text: target, after: context)
}
