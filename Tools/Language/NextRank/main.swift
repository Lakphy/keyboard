// Offline conditional logit. Keep one source's numeric features in memory,
// process rows in the fixed sample order, and never persist the training text.
import Foundation

private struct Samples {
    private var values = [Float]()
    private var offsets = [0]
    private let columns = 19

    mutating func add(context: String, target: UInt64, model: AssociationModel, links: WordLinkIndex) {
        let history = AssociationModel.history(context)
        let head = model.predictions(history, limit: 9)
        if let hint = model.suggestions(history, limit: 1).first,
           hint.key > 65535, hint.source >= 2, hint.text == head.first { return }
        let baseline = head.map { $0.utf8.count <= 12 ? AssociationModel.history($0) : 0 }
        let suffix = links.evidence(after: context)
        let lexical = model.predictionSignals(after: context)
        // Include hard negatives outside the displayed row. No filtering
        // by the correct choice until after the shortlist has been formed.
        var keys = baseline.filter { $0 > 0 }
        func eligible(_ key: UInt64) -> Bool {
            let hit = lexical[key] ?? TopicIndex.Signal()
            return !baseline.contains(key) && (suffix[key] ?? 0) + hit.adjacent + hit.related >= 0.004
        }
        let extras = Set(lexical.keys).union(suffix.keys).filter(eligible)
        keys.append(contentsOf: extras.sorted())
        guard keys.count >= 2, keys.contains(target) else { return }
        for key in keys {
            let x = links.rankingFeatures(key, baseline: baseline, history: history,
                                          suffix: suffix[key] ?? 0, lexical: lexical[key] ?? TopicIndex.Signal())
            values.append(key == target ? 1 : 0)
            for i in 0..<16 { values.append(Float(x.base[i])) }
            for i in 0..<3 { values.append(Float(x.interaction[i])) }
        }
        offsets.append(values.count)
    }

    func report(_ source: String) {
        precondition(offsets.count > 1)
        let zeros = [Double](repeating: 0, count: columns)
        var model = zeros, first = zeros, second = zeros, stable = zeros
        var scores = [Double]()
        // Maximize the probability of the observed word against its own
        // alternatives. Subtract the largest logit for numerical stability.
        for epoch in 0..<10 {
            let rate = 0.018 / (1 + 0.25 * Double(epoch))
            var gradient = zeros, batch = 0
            for row in 1..<offsets.count {
                let starts = stride(from: offsets[row - 1], to: offsets[row], by: columns + 1)
                scores.removeAll(keepingCapacity: true)
                var best = -Double.infinity
                for pos in starts {
                    var score = 0.0
                    for j in 0..<columns { score += model[j] * Double(values[pos + 1 + j]) }
                    scores.append(score)
                    best = max(best, score)
                }
                var sum = 0.0
                for j in scores.indices {
                    scores[j] = exp(scores[j] - best)
                    sum += scores[j]
                }
                for (i, pos) in starts.enumerated() {
                    let error = Double(values[pos]) - scores[i] / sum
                    for j in 0..<columns { gradient[j] += error * Double(values[pos + 1 + j]) }
                }
                batch += 1
                if batch < 128 && row + 1 != offsets.count { continue }
                for j in 0..<columns {
                    let g = gradient[j] / Double(batch) - 0.0005 * model[j]
                    first[j] = 0.9 * first[j] + 0.1 * g
                    second[j] = 0.99 * second[j] + 0.01 * g * g
                    model[j] += rate * first[j] / (sqrt(second[j]) + 1e-7)
                    stable[j] = 0.98 * stable[j] + 0.02 * model[j]
                    gradient[j] = 0
                }
                batch = 0
            }
        }
        print("\(source) \(offsets.count - 1) rows")
        print(stable.map { String(format: "%.5f", $0) }.joined(separator: ", "))
    }
}

let model = try AssociationModel(url: URL(filePath: "Data/Language/contexts.kbl"))
let links = try WordLinkIndex(url: URL(filePath: "Data/Language/links.kbt"))
private var training = Samples()
var current = ""
while let line = readLine() {
    let parts = line.split(separator: "\t")
    precondition(parts.count == 3)
    if current != parts[0] {
        if !current.isEmpty { training.report(current) }
        current = String(parts[0])
        training = Samples()
    }
    training.add(context: String(parts[1]), target: AssociationModel.history(String(parts[2])),
                 model: model, links: links)
}
training.report(current)
