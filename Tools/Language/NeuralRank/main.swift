// The examples are actual production shortlists. All competing entries
// have the same verified initials as the target, including rare distractors.
import Foundation

let lexicon = try Lexicon(url: URL(filePath: "build/pinyin.kbd"))
let model = try AssociationModel(url: URL(filePath: "Data/Language/contexts.kbl"))
guard let index = model.initials, model.hasWordLinks, model.hasTopics, model.hasWrittenLinks else {
    fatalError("Incomplete model directory")
}

// With an explicit KBN1 path, replay the held-out positions through the
// actual FP16/SIMD loader instead of the full-precision training network.
let check = try CommandLine.arguments.dropFirst().first.map { try NeuralRanker(url: URL(filePath: $0)) }
var verified = 0, before = 0, after = 0, wins = 0, losses = 0
var output = Data()
func append<T>(_ value: T) {
    withUnsafeBytes(of: value) { output.append(contentsOf: $0) }
}

while let line = readLine() {
    let fields = line.split(separator: "\t")
    if check != nil && fields[1] != "1" { continue }
    let context = String(fields[2]), code = Array(fields[3].utf8)
    let word = AssociationModel.history(String(fields[4]))
    let history = AssociationModel.history(context)
    let predicate = AssociationModel.predicate(before: history, context: context)
    let hints = Lexicon.directHints(count: code.count, history: history, predicate: predicate, model: model)
    let cues = Lexicon.initialCues(direct: hints, compounds: lexicon.compoundEvidence(code, history: history),
                                  history: history, predicate: predicate)
    let row = index.shortlist(code, after: context, cues: cues, semantic: model.abbreviationEvidence(after: context),
                              predicate: predicate, model: model)
    guard row.count > 1, let chosen = row.firstIndex(where: { $0.key == word }) else { continue }
    let base = InitialsRanker.promotion(row, weights: InitialsRanker.weights)
    if let check {
        let winner = check.promotion(row, baseline: base, history: history, length: code.count)
        verified += 1
        if base == chosen { before += 1 }
        if winner == chosen { after += 1 }
        if base == chosen && winner != chosen { losses += 1 }
        if base != chosen && winner == chosen { wins += 1 }
        continue
    }
    append(history)
    append(UInt8(fields[0])!)
    append(UInt8(fields[1])!)
    append(UInt8(row.count))
    append(UInt8(chosen))
    append(UInt8(base))
    append(UInt8(code.count))
    append(UInt16(0))
    for item in row {
        append(item.key)
        append(Float(item.score))
        append(item.prior)
        append(item.lift)
        append(item.link)
        append(item.cue)
        append(item.frequency)
        append(item.crossing)
        append(item.intrinsic)
    }
    if output.count > 1 << 20 {
        try FileHandle.standardOutput.write(contentsOf: output)
        output.removeAll(keepingCapacity: true)
    }
}
try FileHandle.standardOutput.write(contentsOf: output)
if check != nil {
    print("Swift replay", verified, "baseline", before, "gated", after, "wins", wins, "losses", losses)
    precondition(verified == 198_980 && before == 141_624 && after > before)
}
