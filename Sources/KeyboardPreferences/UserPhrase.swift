import Foundation

public struct UserPhrase: Codable, Hashable, Identifiable, Sendable {
    public let code: String
    public let text: String
    public var id: Self { self }

    init(code: String, text: String) throws {
        self.code = try Self.normalize(code)
        let text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text.rangeOfCharacter(from: .controlCharacters) == nil
        else { throw PhraseError.invalidText }
        self.text = text
    }

    static func normalize(_ code: String) throws -> String {
        let code = code.lowercased()
            .replacingOccurrences(of: "ü", with: "v")
            .replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespaces)
        let syllables = code.split(whereSeparator: { $0 == " " || $0 == "'" })
        let letters = syllables.joined()
        guard (1...64).contains(letters.utf8.count),
              letters.utf8.allSatisfy({ (97...122).contains($0) }),
              !code.hasPrefix("'"), !code.hasSuffix("'"), !code.contains("''")
        else { throw PhraseError.invalidCode }
        return syllables.joined(separator: " ")
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(code: values.decode(String.self, forKey: .code),
                      text: values.decode(String.self, forKey: .text))
    }

    var compactCode: String { code.filter { $0 != " " } }
}

enum PhraseError: LocalizedError {
    case invalidCode, invalidText, duplicate, busy, unavailable, encoding, noEntries

    var errorDescription: String? {
        switch self {
        case .invalidCode: "拼音需要 1 到 64 个英文字母。可用空格或撇号分隔音节，用 v 代替 ü。"
        case .invalidText: "请输入词条，内容不能包含换行或制表符。"
        case .duplicate: "词库中已有相同的词条和拼音。"
        case .busy: "正在更新词库，请稍后再试。"
        case .unavailable: "无法读取已有词库。为保护原文件，已暂停修改。"
        case .encoding: "无法识别文件编码。请将词库存为 UTF-8 纯文本。"
        case .noEntries: "未找到有效词条。请用制表符分隔拼音和词条，每行一条。"
        }
    }
}

struct ImportReport: Sendable {
    var added = 0
    var duplicates = 0
    var invalid = 0
    var firstInvalidLine: Int?

    var message: String {
        var parts = ["已导入 \(added) 条"]
        if duplicates > 0 { parts.append("重复 \(duplicates) 条") }
        if let firstInvalidLine { parts.append("跳过 \(invalid) 行（首处在第 \(firstInvalidLine) 行）") }
        return parts.joined(separator: "，")
    }
}

enum PhraseFile {
    static func export(_ entries: [UserPhrase]) -> Data {
        var result = "# 拼音\t词条\n"
        for entry in entries { result += "\(entry.code)\t\(entry.text)\n" }
        return Data(result.utf8)
    }

    /// Accept code-first TSV and Rime's text, code, optional weight columns.
    /// A bare two-column row with two Latin fields defaults to code first.
    static func merge(_ data: Data, into existing: [UserPhrase]) throws -> ([UserPhrase], ImportReport) {
        guard let input = String(data: data, encoding: .utf8) else { throw PhraseError.encoding }
        var seen = Set(existing)
        var result = existing
        var report = ImportReport()
        var inHeader = false
        var rime = false
        let lines = input.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for (offset, line) in lines.enumerated() {
            let row = line.trimmingCharacters(in: CharacterSet(charactersIn: " \u{FEFF}"))
            if row.isEmpty || row.hasPrefix("#") { continue }
            if row == "---" { inHeader = true; rime = true; continue }
            if row == "..." { inHeader = false; continue }
            if inHeader { continue }

            let fields = row.components(separatedBy: "\t")
            guard let entry = phrase(fields, rime: rime) else {
                report.invalid += 1
                if report.firstInvalidLine == nil { report.firstInvalidLine = offset + 1 }
                continue
            }
            if seen.insert(entry).inserted {
                result.append(entry)
                report.added += 1
            } else {
                report.duplicates += 1
            }
        }
        guard report.added + report.duplicates > 0 else { throw PhraseError.noEntries }
        return (result, report)
    }

    private static func phrase(_ fields: [String], rime: Bool) -> UserPhrase? {
        guard fields.count == 2 || fields.count == 3 else { return nil }
        if fields.count == 3 {
            let weight = fields[2].trimmingCharacters(in: .whitespaces)
            let value = weight.hasSuffix("%") ? String(weight.dropLast()) : weight
            if !weight.isEmpty, Double(value)?.isFinite != true { return nil }
        }
        if !rime, fields.count == 2, let item = try? UserPhrase(code: fields[0], text: fields[1]) {
            return item
        }
        return try? UserPhrase(code: fields[1], text: fields[0])
    }
}
