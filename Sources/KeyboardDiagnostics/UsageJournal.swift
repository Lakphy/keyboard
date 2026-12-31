import Foundation

/// A separate local file with its own switch. Never a member of UsageReport.
public struct ChoiceSample: Codable, Sendable {
    public let first: String
    public let chosen: String
    public let rank: Int
    public let kind: InputKind
    public let context: Bool
    let day: Int
    private(set) var occurrences = 1

    static func shortWord(_ text: String) -> Bool {
        (1...4).contains(text.unicodeScalars.count)
            && text.unicodeScalars.allSatisfy { (0x4e00...0x9fff).contains($0.value) }
    }

    var valid: Bool {
        kind.allowsSample && (2...100).contains(rank) && (1...100_000_000).contains(occurrences)
            && first != chosen && Self.shortWord(first) && Self.shortWord(chosen)
    }

    public var description: String {
        let position = rank == 100 ? "100+" : String(rank)
        return "\(first) → \(chosen)　第 \(position) 项 · \(kind.label) · \(context ? "有" : "无")前文 · \(occurrences) 次"
    }

    init?(first: String, chosen: String, rank: Int, kind: InputKind, context: Bool, day: Int) {
        self.first = first
        self.chosen = chosen
        self.rank = min(rank, 100)
        self.kind = kind
        self.context = context
        self.day = day
        guard valid else { return nil }
    }

    mutating func combine(_ earlier: Self) {
        occurrences = min(100_000_000, earlier.occurrences + occurrences)
    }
}

struct ChoiceFile: Codable, Sendable {
    var schema = 1
    var pairs: [ChoiceSample] = []

    mutating func forget(_ text: String) {
        pairs.removeAll { $0.first == text || $0.chosen == text }
    }

    mutating func add(_ sample: ChoiceSample) {
        var latest = sample
        if let index = pairs.firstIndex(where: {
            $0.first == sample.first && $0.chosen == sample.chosen && $0.kind == sample.kind
                && $0.context == sample.context && $0.rank == sample.rank
        }) {
            let previous = pairs.remove(at: index)
            // Counting within the same date avoids extending the lifetime of expired counts.
            if previous.day == sample.day { latest.combine(previous) }
        }
        pairs.insert(latest, at: 0)
        if pairs.count > 100 { pairs.removeLast() }
    }
}

public struct UsageJournal: Sendable {
    let storage: ReportStorage
    public init(directory: URL) { storage = ReportStorage(directory: directory) }

    /// CLI read-only path. Never open the sample file.
    public func report(now: Date = Date()) throws -> UsageReport {
        var report = try UsageReport.decode(storage.read())
        report.prune(DayWindow(now: now))
        return report
    }

    @discardableResult func update(_ batch: Batch? = nil, now: Date = Date()) throws -> UsageReport {
        try storage.withExclusiveAccess {
            let window = DayWindow(now: now)
            var report = try UsageReport.decode(storage.read())
            var changed = report.prune(window)
            if let batch, window.days.contains(batch.day) {
                try report.merge(batch)
                changed = true
            }
            if changed { try storage.write(JSONEncoder().encode(report)) }
            return report
        }
    }

    @discardableResult func updateChoices(_ additions: [ChoiceSample] = [], forgetting text: String? = nil,
                                           now: Date = Date()) throws -> [ChoiceSample] {
        try storage.withExclusiveAccess {
            let days = DayWindow(now: now).days.prefix(7)
            var file = ChoiceFile()
            if let data = try storage.readChoices() {
                guard let decoded = try? JSONDecoder().decode(ChoiceFile.self, from: data),
                      decoded.schema == 1, decoded.pairs.count <= 100, decoded.pairs.allSatisfy(\.valid)
                else { throw DiagnosticsError.invalid }
                file = decoded
            }
            let before = file.pairs.count
            file.pairs.removeAll { !days.contains($0.day) }
            for pair in additions.reversed() where days.contains(pair.day) { file.add(pair) }
            if let text { file.forget(text) }
            if before != file.pairs.count || !additions.isEmpty {
                if file.pairs.isEmpty { try storage.clearChoices() }
                else { try storage.writeChoices(JSONEncoder().encode(file)) }
            }
            return file.pairs
        }
    }

    func clear(onlyChoices: Bool) throws {
        try storage.withExclusiveAccess {
            if onlyChoices { try storage.clearChoices() }
            else { try storage.clear() }
        }
    }
}
