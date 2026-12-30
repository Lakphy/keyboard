// Conditional log likelihood over the production shortlist. The base
// score is an offset, so the learned weights describe a residual.
import Foundation

typealias Vector = SIMD4<Double>
struct Example {
    let row: [InitialsRanker.Entry]
    let chosen: Int
}

let lexicon = try Lexicon(url: URL(filePath: "build/pinyin.kbd"))
let model = try AssociationModel(url: URL(filePath: "Data/Language/contexts.kbl"))
guard let index = model.initials, model.hasWordLinks, model.hasTopics, model.hasWrittenLinks else {
    fatalError("Incomplete model directory")
}

var training = [Example]()
var validation = [Example]()
var counts = [0, 0]
while let line = readLine() {
    let fields = line.split(separator: "\t")
    let domain = Int(fields[0])!
    guard counts[domain] < 120_000 else { continue }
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
    let example = Example(row: row, chosen: chosen)
    if fields[1] == "1" { validation.append(example) } else { training.append(example) }
    counts[domain] += 1
}
precondition(counts == [120_000, 120_000])

// The Hessian is a covariance plus a strictly positive diagonal. Solve
// the four-dimensional Newton step without an external training runtime.
func step(_ samples: [Example], weights: Vector) -> Vector {
    let ridge = 0.1 * Double(samples.count)
    var gradient = ridge * weights
    var hessian = [Vector](repeating: .zero, count: 4)
    for i in 0..<4 { hessian[i][i] = ridge }
    for sample in samples {
        var total = 0.0, mean = Vector.zero
        var logits = SIMD16<Double>.zero
        for (i, entry) in sample.row.enumerated() {
            let p = exp(entry.score - sample.row[0].score + (weights * entry.features).sum())
            logits[i] = p
            mean += entry.features * p
            total += p
        }
        mean /= total
        gradient += mean - sample.row[sample.chosen].features
        for (i, entry) in sample.row.enumerated() {
            let residual = entry.features - mean
            let weighted = residual * (logits[i] / total)
            for j in 0..<4 { hessian[j] += residual[j] * weighted }
        }
    }
    for i in 0..<4 {
        let pivot = hessian[i][i]
        hessian[i] /= pivot
        gradient[i] /= pivot
        for j in 0..<4 where j != i {
            let factor = hessian[j][i]
            hessian[j] -= factor * hessian[i]
            gradient[j] -= factor * gradient[i]
        }
    }
    return weights - gradient
}

var weights = Vector.zero
for _ in 0..<6 { weights = step(training, weights: weights) }
let before = validation.filter { $0.chosen == 0 }.count
let after = validation.filter { InitialsRanker.promotion($0.row, weights: weights) == $0.chosen }.count
print("train", training.count, "validation", validation.count, "top1", before, "->", after)
print((0..<4).map { String(format: "%.6f", weights[$0]) }.joined(separator: ", "))
