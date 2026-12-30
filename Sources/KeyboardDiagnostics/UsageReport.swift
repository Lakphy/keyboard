import Foundation

/// Only closed dimensions cross the boundary into the aggregate report.
/// No client identifier, key, spelling, candidate or editor text is accepted.
public enum UsageEvent: String, CaseIterable, Sendable {
    case launch, missingModel, missingInitials, missingTopics, missingLinks, missingWrittenLinks, missingContinuations
    case missingInitialsGrammar, missingContinuationScorer, missingInitialsExpert, missingWordMixer
    case selection, segment, rawReturn, cancelled, expanded, edited, navigated, emptyList
    case confirmedByNumber, confirmedBySpace, confirmedByReturn, confirmedByClick, confirmedByTab
    case predictionEmpty, predictionShown, predictionAccepted, predictionDismissed, predictionReplaced
    case predictionCompared, predictionHit1, predictionHit5, predictionHitVisible
    case insertionUnverified
}

public enum InputKind: String, Codable, CaseIterable, Sendable {
    case initials2, initials3, initials4, longInitials, full, mixed, partial, preferred, filtered
    case stroke, english, other, prediction

    var label: String {
        switch self {
        case .initials2: "双首字母"
        case .initials3: "三首字母"
        case .initials4: "四首字母"
        case .longInitials: "五个及以上首字母"
        case .full: "全拼"
        case .mixed: "混合简拼"
        case .partial: "未拼完"
        case .preferred: "个人词条或学习"
        case .filtered: "筛选后"
        case .stroke: "笔画"
        case .english: "英文"
        case .other: "其他"
        case .prediction: "续词"
        }
    }

    var initials: Bool { [.initials2, .initials3, .initials4, .longInitials].contains(self) }
    public var allowsSample: Bool { initials || self == .full || self == .mixed || self == .partial }

    func group(_ context: Bool) -> String { rawValue + (context ? ".context" : ".isolated") }
}

public enum Timing: String, CaseIterable, Sendable {
    case conversion, prediction
    // Bucket upper bounds, followed by one overflow bucket.
    static let bounds = [10, 25, 50, 75, 100, 150, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000, 33_000, 66_000]
}

enum DiagnosticsError: LocalizedError {
    case invalid, write
    var errorDescription: String? {
        switch self {
        case .invalid: "诊断文件损坏或版本不兼容。已保留原文件，可清除后重新开始。"
        case .write: "本机诊断写入失败，最近一批记录可能缺失。请检查文件权限和可用空间。"
        }
    }
}

// Also bounds arithmetic when aggregating a hand-edited file across all days.
private let maximumCount = 100_000_000

struct Counters: Codable, Sendable {
    var events: [String: Int] = [:]
    var ranks: [String: [Int]] = [:]
    var microseconds: [String: [Int]] = [:]

    mutating func record(_ event: UsageEvent) {
        events[event.rawValue, default: 0] += 1
    }

    mutating func select(_ kind: InputKind, context: Bool, rank: Int, method: UsageEvent) {
        guard rank > 0 else { return }
        record(kind == .prediction ? .predictionAccepted : .selection)
        record(method)
        ranks[kind.group(context), default: Array(repeating: 0, count: 10)][min(rank, 10) - 1] += 1
    }

    mutating func measure(_ timing: Timing, nanos: UInt64) {
        let index = Timing.bounds.firstIndex { nanos <= UInt64($0) * 1000 } ?? Timing.bounds.count
        microseconds[timing.rawValue, default: Array(repeating: 0, count: Timing.bounds.count + 1)][index] += 1
    }

    mutating func merge(_ other: Self) {
        func add(_ lhs: [Int], _ rhs: [Int]) -> [Int] { zip(lhs, rhs).map(+) }
        events.merge(other.events, uniquingKeysWith: +)
        ranks.merge(other.ranks, uniquingKeysWith: add)
        microseconds.merge(other.microseconds, uniquingKeysWith: add)
    }

    private static let groups = Set(InputKind.allCases.flatMap { [$0.group(true), $0.group(false)] })
    var valid: Bool {
        let range = 0...maximumCount
        return events.allSatisfy { UsageEvent(rawValue: $0.key) != nil && range.contains($0.value) }
            && ranks.allSatisfy { Self.groups.contains($0.key) && $0.value.count == 10
                && $0.value.allSatisfy(range.contains) }
            && microseconds.allSatisfy { Timing(rawValue: $0.key) != nil && $0.value.count == Timing.bounds.count + 1
                && $0.value.allSatisfy(range.contains) }
    }
}

struct DayWindow: Sendable {
    let days: [Int]
    var today: Int { days[0] }
    let nextDay: Date
    init(now: Date) {
        let calendar = Calendar(identifier: .gregorian)
        let start = calendar.startOfDay(for: now)
        nextDay = calendar.date(byAdding: .day, value: 1, to: start)!
        days = (0..<14).map { age in
            let date = calendar.date(byAdding: .day, value: -age, to: start)!
            let components = calendar.dateComponents([.year, .month, .day], from: date)
            return components.year! * 10000 + components.month! * 100 + components.day!
        }
    }
}

struct Batch: Codable, Sendable {
    let day: Int
    let build: Int
    let model: Int
    var totals = Counters()
}

/// Statistics for local calendar days, partitioned by software and ranking version.
public struct UsageReport: Codable, Sendable {
    private var schema = 1
    private var bucketUpperBoundsUS = Timing.bounds
    private(set) var batches: [Batch] = []

    static func decode(_ data: Data?) throws -> Self {
        guard let data else { return Self() }
        guard let report = try? JSONDecoder().decode(Self.self, from: data),
              report.schema == 1, report.bucketUpperBoundsUS == Timing.bounds, report.batches.count <= 64,
              report.batches.allSatisfy({ (0...999999999).contains($0.build) && (0...9999).contains($0.model)
                  && $0.totals.valid }) else { throw DiagnosticsError.invalid }
        return report
    }

    @discardableResult mutating func prune(_ window: DayWindow) -> Bool {
        let before = batches.count
        batches.removeAll { !window.days.contains($0.day) }
        return batches.count != before
    }

    mutating func merge(_ batch: Batch) throws {
        if let index = batches.firstIndex(where: {
            $0.day == batch.day && $0.build == batch.build && $0.model == batch.model
        }) {
            batches[index].totals.merge(batch.totals)
            guard batches[index].totals.valid else { throw DiagnosticsError.invalid }
        } else {
            batches.append(batch)
            batches.sort { $0.day < $1.day }
            if batches.count > 64 { batches.removeFirst() }
        }
    }

    public func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public func count(_ event: UsageEvent) -> Int {
        batches.reduce(0) { $0 + ($1.totals.events[event.rawValue] ?? 0) }
    }

    private func ranks(_ kinds: [InputKind], context: Bool? = nil) -> [Int] {
        var result = Array(repeating: 0, count: 10)
        let keys = kinds.flatMap { kind in (context.map { [$0] } ?? [true, false]).map(kind.group) }
        for batch in batches {
            for key in keys {
                guard let values = batch.totals.ranks[key] else { continue }
                for index in result.indices { result[index] += values[index] }
            }
        }
        return result
    }

    public func selected(_ kind: InputKind, context: Bool) -> Int {
        ranks([kind], context: context).reduce(0, +)
    }

    private func rate(_ part: Int, _ total: Int) -> String {
        total == 0 ? "—" : String(format: "%.1f%%", Double(part) * 100 / Double(total))
    }

    public var firstInitials: String {
        let values = ranks(InputKind.allCases.filter(\.initials))
        return rate(values[0], values.reduce(0, +))
    }
    public var adoption: String { rate(count(.predictionAccepted), count(.predictionShown)) }

    public var summary: String {
        let typed = InputKind.allCases.filter { $0 != .prediction }
        var lines: [String] = []
        if let start = batches.first?.day, let end = batches.last?.day {
            lines.append("\(start) – \(end)　\(Set(batches.map(\.day)).count) 个记录日")
        } else { return "最近 14 天暂无统计。" }
        func describe(_ label: String, _ values: [Int]) -> String {
            let total = values.reduce(0, +)
            return "\(label)　\(total) 次　首选 \(rate(values[0], total))　前五 \(rate(values.prefix(5).reduce(0, +), total))"
        }
        lines.append(describe("完整选词", ranks(typed)))
        // Start with the largest number of manual alternatives. A tiny
        // sample with a low first-choice rate should not dominate the list.
        var groups: [(label: String, ranks: [Int], alternatives: Int)] = []
        for kind in typed {
            for context in [false, true] {
                let values = ranks([kind], context: context)
                if values.contains(where: { $0 > 0 }) {
                    let label = kind.label + (context ? " · 有前文" : " · 无前文")
                    groups.append((label, values, values.dropFirst().reduce(0, +)))
                }
            }
        }
        groups.sort { $0.alternatives > $1.alternatives }
        if let top = groups.first, top.alternatives > 0 {
            let deep = top.ranks.dropFirst(5).reduce(0, +)
            lines.append("非首选最多　\(top.label)　\(top.alternatives) 次，其中第六项及以后 \(deep) 次")
        }
        for group in groups { lines.append(describe(group.label, group.ranks)) }
        lines.append("分段选择 \(count(.segment))　回车原样提交 \(count(.rawReturn))　取消 \(count(.cancelled))")
        lines.append("修改拼写 \(count(.edited))　展开 \(count(.expanded))　候选导航 \(count(.navigated))")
        lines.append("续词展示 \(count(.predictionShown))　直接采用 \(count(.predictionAccepted))　继续输入 \(count(.predictionReplaced))")
        let compared = count(.predictionCompared)
        if compared > 0 {
            lines.append("续词与随后选词比对 \(compared) 次　首项 \(rate(count(.predictionHit1), compared))　前五 \(rate(count(.predictionHit5), compared))　可见项 \(rate(count(.predictionHitVisible), compared))")
        }
        for timing in Timing.allCases {
            let values = batches.compactMap { $0.totals.microseconds[timing.rawValue] }
            let bins = values.reduce(Array(repeating: 0, count: Timing.bounds.count + 1)) { zip($0, $1).map(+) }
            let n = bins.reduce(0, +)
            guard n > 0 else { continue }
            func quantile(_ p: Int) -> String {
                var sum = 0
                for (i, bound) in Timing.bounds.enumerated() {
                    sum += bins[i]
                    if sum * 100 >= n * p { return "≤\(bound)" }
                }
                return ">\(Timing.bounds.last!)"
            }
            let name = timing == .conversion ? "组词" : "续词"
            lines.append("\(name)耗时（微秒，\(n) 次）　P50 \(quantile(50))　P95 \(quantile(95))　P99 \(quantile(99))")
        }
        if count(.insertionUnverified) > 0 {
            lines.append("需要核对上屏位置但未能确认 \(count(.insertionUnverified)) 次，已排除相应样例和续词比对。")
        }
        let failures = [UsageEvent.missingModel, .missingTopics, .missingLinks, .missingWrittenLinks, .missingInitials, .missingContinuations,
                        .missingInitialsGrammar, .missingContinuationScorer, .missingInitialsExpert, .missingWordMixer]
        if failures.contains(where: { count($0) > 0 }) { lines.append("有联想资源加载失败，请检查安装包。") }
        lines.append("首选占比反映选择习惯，不能直接衡量准确率。")
        return lines.joined(separator: "\n")
    }
}
