import Foundation
let args = CommandLine.arguments
let dir = URL(filePath: args[1], directoryHint: .isDirectory)
let lexicon = try Lexicon(url: dir.appending(path: "pinyin.kbd"))
let association = try AssociationModel(url: dir.appending(path: "contexts.kbl"))
let model = try ContextModel(directory: dir)
let index = try RecallIndex(url: URL(filePath: args[2]))
let work = ContextWorkspace()
var buffer = Data()
var total = 0, included = 0
while let line = readLine() {
    let fields = line.split(separator: "\t")
    guard fields.count >= 3 else { continue }
    let domain = Int(fields[0])!, left = String(fields[1]), target = String(fields[2])
    let cache = AssociationModel.Evidence()
    let baseline = association.predictions(AssociationModel.history(left), after: left, limit: 9, evidence: cache)
    let row = lexicon.continuations(after: left, baseline: baseline)
    let options = ContinuationFusion.choices(row, after: left, association: association, model: model, workspace: work, evidence: cache, recall: index, training: true)
    total += 1
    if let label = options.firstIndex(where: { $0.word == target }), !options.isEmpty {
        included += 1
        var header = SIMD4<Int32>(Int32(domain), Int32(label), Int32(options.count), Int32(target.utf16.count))
        withUnsafeBytes(of: &header) { buffer.append(contentsOf: $0) }
        for option in options {
            withUnsafeBytes(of: option.features) { buffer.append(contentsOf: $0) }
            withUnsafeBytes(of: option.additional) { buffer.append(contentsOf: $0) }
        }
        if buffer.count >= 1000000 { FileHandle.standardOutput.write(buffer); buffer.removeAll(keepingCapacity: true) }
    }
}
FileHandle.standardOutput.write(buffer)
FileHandle.standardError.write(Data("total \(total) recalled \(included)\n".utf8))
