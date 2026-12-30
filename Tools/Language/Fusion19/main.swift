import Foundation

let args = CommandLine.arguments
let dir = URL(filePath: args[1], directoryHint: .isDirectory)
let lexicon = try Lexicon(url: dir.appending(path:"pinyin.kbd"))
let language = try AssociationModel(url: dir.appending(path:"contexts.kbl"))
let model = try ContextModel(directory: dir)
let base = try ContinuationScorer(url: dir.appending(path:"fusion.kbf"))
let expanded = try ExpandedIndex(url: URL(filePath: args[2]))
let memory = try WordMemory(url: URL(filePath: args[3]))
memory.compile()
let active = ContextWorkspace()
var n = 0, hit = 0, buffer = Data()
let developing = args[4] == "develop"
let mix = developing ? try WordMixer(in: URL(filePath: args[5])) : nil
while let line = readLine() {
    let columns = line.split(separator:"\t")
    let domain = Int(columns[0])!
    let context = String(columns[1]), word = String(columns[2])
    if word.utf16.count < 2 { continue }
    let evidence = AssociationModel.Evidence()
    let baseline = language.predictions(AssociationModel.history(context),after:context,limit:9,evidence:evidence)
    var row = lexicon.continuations(after: context, baseline: baseline)
    let choices = ContinuationFusion.choices(row,after:context,association:language,model:model,workspace:active,
                                              evidence:evidence,recall:base.recall)
    let protected = baseline.first != row.first
    base.rerank(&row,choices:choices,protect:protected)
    let options = WordMixer.pool(row,after:context,evidence:evidence,model:model,workspace:active,language:language,memory:memory,expanded:expanded)
    n += 1
    if let mix {
        var copy = row
        mix.combine(&copy, pool: options, protect: protected || (choices.first?.features[15] ?? 0) >= 2)
        let scores = options.map { "\($0.word)=\(mix.score($0))" }
        print(domain,word,row.joined(separator:" "),copy.joined(separator:" "),scores.joined(separator:" "),separator:"\t")
    } else if options.count >= 2, let label = options.firstIndex(where: { $0.word == word }) {
        var header = SIMD4<Int32>(Int32(domain),Int32(label),Int32(options.count),Int32(columns[3])!)
        withUnsafeBytes(of:&header) { buffer.append(contentsOf:$0) }
        for o in options {
            var fields = SIMD32<Float16>(o.features)
            withUnsafeBytes(of:&fields) { buffer.append(contentsOf:$0) }
            var key = AssociationModel.history(o.word)
            withUnsafeBytes(of:&key) { buffer.append(contentsOf:$0) }
        }
        hit += 1
        if buffer.count > 1_000_000 { FileHandle.standardOutput.write(buffer); buffer.removeAll(keepingCapacity:true) }
    }
    if n % 10000 == 0 { FileHandle.standardError.write(Data("positions \(n) retained \(hit)\n".utf8)) }
}
FileHandle.standardOutput.write(buffer)
FileHandle.standardError.write(Data("done \(n) retained \(hit)\n".utf8))
