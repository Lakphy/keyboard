import Foundation
import KeyboardPinyin

@main struct TeacherPools {
    static func main() throws {
        let dir = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
        let e = PinyinEngine(lexicon: try Lexicon(url: dir.appending(path: "pinyin.kbd")))
        e.languageModel = try AssociationModel(url: dir.appending(path: "contexts.kbl"))
        precondition(e.loadContextModel(in: dir))
        var seen = Set<String>()
        var written = 0
        while let line = readLine() {
            let p = line.split(separator: "\t").map(String.init)
            guard p.count == 3, p[2].count >= 2, p[2].count <= 4, p[1].count <= 32,
                  p[0] == "0" || p[0] == "1", seen.insert(p[1]).inserted else { continue }
            var row = e.predictions(after: p[1], limit: 9).filter { (2...4).contains($0.count) }
            if !row.contains(p[2]) { row.append(p[2]) }
            guard row.count >= 3 else { continue }
            print(([p[1]] + row).joined(separator: "\t"))
            written += 1
            if written == 20_000 { break }
        }
    }
}
