import Foundation
import Testing
@testable import KeyboardDiagnostics

struct UsageReportTests {
    private let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    private var journal: UsageJournal { UsageJournal(directory: root) }

    private func sample(day: Int, chosen: String = "测试", rank: Int = 2) throws -> ChoiceSample {
        try #require(ChoiceSample(first: "测式", chosen: chosen, rank: rank, kind: .full, context: true, day: day))
    }

    @Test func retentionUsesLocalCalendarDaysAndRejectsFutureRecords() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let calendar = Calendar(identifier: .gregorian)
        let now = try #require(calendar.date(from: DateComponents(year: 2024, month: 3, day: 4, hour: 23)))
        let window = DayWindow(now: now)
        #expect(window.days.count == 14)
        #expect(window.today == 20240304)
        #expect(window.days[4] == 20240229)
        #expect(window.days[13] == 20240220)
        #expect(window.nextDay == calendar.date(from: DateComponents(year: 2024, month: 3, day: 5)))
        for day in [20240219, 20240220, 20240304, 20240305] {
            try journal.update(Batch(day: day, build: 1, model: 1), now: now)
        }
        let original = try journal.storage.read()
        #expect(try journal.report(now: now).batches.map(\.day) == [20240220, 20240304])
        #expect(try journal.report(now: window.nextDay).batches.map(\.day) == [20240304])
        #expect(try journal.storage.read() == original) // CLI reads never rewrite the file.
        try journal.update(now: window.nextDay)
        #expect(try UsageReport.decode(journal.storage.read()).batches.map(\.day) == [20240304])

        let pairs = try [
            sample(day: 20240305, chosen: "未来"), sample(day: 20240304, chosen: "今天"),
            sample(day: 20240227, chosen: "保留"), sample(day: 20240226, chosen: "过期")
        ]
        #expect(try journal.updateChoices(pairs, now: now).map(\.chosen) == ["今天", "保留"])
        #expect(try journal.updateChoices(now: window.nextDay).map(\.chosen) == ["今天"])
        let earlier = try #require(calendar.date(byAdding: .day, value: -1, to: now))
        #expect(try journal.update(now: earlier).batches.isEmpty)
        #expect(try journal.updateChoices(now: earlier).isEmpty)
        #expect(try journal.storage.readChoices() == nil)
    }

    @Test func pairsKeepLatestHundredAndCountDuplicatesOnlyOnSameDay() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let window = DayWindow(now: now)
        let additions = try (0...100).map { index in
            try sample(day: window.days[1], chosen: String(try #require(UnicodeScalar(0x4e00 + index))))
        }
        let saved = try journal.updateChoices(additions, now: now)
        #expect(saved.map(\.chosen) == additions.prefix(100).map(\.chosen))
        let old = additions[99]
        var recent = ChoiceFile()
        recent.add(old)
        recent.add(try sample(day: old.day, chosen: old.chosen, rank: 5))
        let merged = try journal.updateChoices(recent.pairs, now: now)
        #expect(merged.count == 100)
        #expect(merged.first?.chosen == old.chosen)
        #expect(merged.first?.occurrences == 1)
        #expect(merged.first?.rank == 5)
        #expect(merged[1].chosen == old.chosen)
        #expect(merged[1].occurrences == 2)
        #expect(merged[1].rank == 2)
        let today = try sample(day: window.today, chosen: old.chosen)
        let refreshed = try journal.updateChoices([today], now: now)
        #expect(refreshed.count == 100)
        #expect(refreshed.first?.occurrences == 1)
        #expect(refreshed.first?.day == window.today)
    }

    @Test func choicesRejectFreeTextAndNonConversionSources() {
        func eligible(_ first: String, _ chosen: String, rank: Int = 2, kind: InputKind = .initials2) -> Bool {
            ChoiceSample(first: first, chosen: chosen, rank: rank, kind: kind, context: false, day: 20240304) != nil
        }
        #expect(eligible("示例", "四字短词"))
        for rejected in ["", "长达五个字", "拼yin", "数1", "标。", "换\n行", "🙂", "字\u{200D}"] {
            #expect(!eligible(rejected, "选词"))
            #expect(!eligible("首选", rejected))
        }
        #expect(!eligible("相同", "相同"))
        #expect(!eligible("首选", "选词", rank: 1))
        for kind in [InputKind.english, .preferred, .filtered, .stroke, .other, .prediction] {
            #expect(!eligible("首选", "选词", kind: kind))
        }
    }

    @Test func summaryCombinesHistogramsAndSeparatesPredictionsAndVersions() throws {
        var report = UsageReport()
        #expect(report.firstInitials == "—")
        #expect(report.adoption == "—")
        var first = Batch(day: 20240304, build: 1, model: 1)
        first.totals.select(.initials2, context: true, rank: 1, method: .confirmedBySpace)
        first.totals.select(.initials2, context: true, rank: 0, method: .confirmedByNumber)
        first.totals.record(.predictionShown)
        first.totals.measure(.conversion, nanos: 10_000)
        first.totals.measure(.conversion, nanos: 10_001)
        try report.merge(first)
        var next = Batch(day: first.day, build: 1, model: 1)
        next.totals.select(.initials2, context: true, rank: 11, method: .confirmedByNumber)
        next.totals.record(.predictionShown)
        next.totals.measure(.conversion, nanos: 25_000)
        next.totals.measure(.conversion, nanos: 66_000_001)
        try report.merge(next)
        let totals = try #require(report.batches.first?.totals)
        #expect(totals.ranks["initials2.context"] == [1, 0, 0, 0, 0, 0, 0, 0, 0, 1])
        let bins = try #require(totals.microseconds["conversion"])
        #expect(bins[0] == 1 && bins[1] == 2 && bins.last == 1)
        var other = Batch(day: first.day, build: 2, model: 1)
        other.totals.select(.prediction, context: true, rank: 2, method: .confirmedByClick)
        try report.merge(other)
        var revised = Batch(day: first.day, build: 2, model: 2)
        revised.totals.select(.full, context: false, rank: 4, method: .confirmedByNumber)
        try report.merge(revised)
        #expect(report.batches.count == 3)
        #expect(report.count(.selection) == 3)
        #expect(report.count(.confirmedByNumber) == 2)
        #expect(report.selected(.initials2, context: true) == 2)
        #expect(report.selected(.initials2, context: false) == 0)
        #expect(report.firstInitials == "50.0%")
        #expect(report.adoption == "50.0%")
        #expect(report.summary.contains("完整选词　3 次　首选 33.3%　前五 66.7%"))
        #expect(report.summary.contains("P50 ≤25　P95 >66000　P99 >66000"))
    }

    @Test func aggregateExportNeverNeedsOrContainsChoiceText() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let day = DayWindow(now: now).today
        let pair = try sample(day: day)
        try journal.updateChoices([pair], now: now)
        var batch = Batch(day: day, build: 1, model: 1)
        batch.totals.select(pair.kind, context: pair.context, rank: pair.rank, method: .confirmedByNumber)
        try journal.update(batch, now: now)
        let report = try journal.report(now: now)
        let exported = try report.json()
        let stored = try #require(try journal.storage.read())
        for data in [stored, exported, Data(report.summary.utf8)] {
            let text = String(decoding: data, as: UTF8.self)
            #expect(!text.contains(pair.first))
            #expect(!text.contains(pair.chosen))
        }
        #expect(try UsageReport.decode(exported).count(.selection) == 1)
        let broken = Data("{".utf8)
        try journal.storage.withExclusiveAccess { try journal.storage.writeChoices(broken) }
        #expect(try journal.report(now: now).json() == exported)
        #expect(throws: DiagnosticsError.self) { try journal.updateChoices([pair], now: now) }
        #expect(try journal.storage.readChoices() == broken)
    }

    @Test func invalidStatisticsAreRejectedWithoutOverwritingOriginalBytes() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        var batch = Batch(day: DayWindow(now: now).today, build: 1, model: 1)
        batch.totals.select(.full, context: false, rank: 1, method: .confirmedBySpace)
        batch.totals.measure(.conversion, nanos: 10_000)
        let valid = try journal.update(batch, now: now)
        let json = String(decoding: try valid.json(), as: UTF8.self)
        var corrupt = ["{"]
        for key in ["selection", "full.isolated", "conversion", "schema"] {
            corrupt.append(json.replacingOccurrences(of: key, with: "unknown"))
        }
        for value in corrupt {
            let bytes = Data(value.utf8)
            try journal.storage.withExclusiveAccess { try journal.storage.write(bytes) }
            #expect(throws: DiagnosticsError.self) { try journal.report(now: now) }
            #expect(throws: DiagnosticsError.self) { try journal.update(batch, now: now) }
            #expect(try journal.storage.read() == bytes)
        }
    }

    @MainActor @Test func disablingDropsPendingEventsAndPurgesChoicesEvenAfterReenabling() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let recorder = UsageRecorder(directory: root)
        recorder.configure(enabled: true, captureChoices: true)
        recorder.record(.selection)
        recorder.sample(first: "首选", chosen: "次选", rank: 2, kind: .full, context: false)
        recorder.flush()
        #expect(try journal.storage.readChoices() != nil)
        recorder.record(.cancelled)
        recorder.sample(first: "首选", chosen: "错词", rank: 3, kind: .full, context: false)
        recorder.configure(enabled: false, captureChoices: true)
        #expect(!recorder.captureChoices)
        recorder.record(.edited)
        recorder.configure(enabled: true, captureChoices: true)
        let report = try await recorder.report()
        #expect(report.count(.selection) == 1)
        #expect(report.count(.cancelled) == 0)
        #expect(report.count(.edited) == 0)
        #expect(try await recorder.choices().isEmpty)
        #expect(try journal.storage.readChoices() == nil)
    }

    @MainActor @Test func forgetRemovesEitherSideOfSavedAndPendingChoicesButKeepsCounts() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let recorder = UsageRecorder(directory: root)
        recorder.configure(enabled: true, captureChoices: true)
        func sample(_ first: String, _ chosen: String) {
            recorder.sample(first: first, chosen: chosen, rank: 2, kind: .full, context: false)
        }
        recorder.record(.selection)
        sample("北京", "背景")
        sample("北景", "北京")
        sample("北京人", "背景人")
        recorder.flush()
        recorder.record(.expanded)
        sample("北京", "北境")
        sample("倍镜", "北京")
        sample("北京人", "背景人")
        sample("首选", "次选")
        recorder.forget("北京")
        recorder.flush()
        let saved = try journal.updateChoices()
        #expect(saved.map(\.first) == ["首选", "北京人"])
        #expect(saved.map(\.chosen) == ["次选", "背景人"])
        #expect(saved.map(\.occurrences) == [1, 2])
        let report = try journal.report()
        #expect(report.count(.selection) == 1)
        #expect(report.count(.expanded) == 1)
        recorder.forget("次选")
        recorder.forget("北京人")
        recorder.flush()
        #expect(try journal.storage.readChoices() == nil)
        sample("北京", "背景")
        #expect(try await recorder.choices().map(\.first) == ["北京"])
    }

    @MainActor @Test func forgetNeverEnablesCaptureOrWritesAnEmptyBatch() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let recorder = UsageRecorder(directory: root)
        try journal.updateChoices([sample(day: DayWindow(now: Date()).today)])
        recorder.forget("测试")
        recorder.flush()
        #expect(!recorder.enabled)
        #expect(!recorder.captureChoices)
        #expect(try journal.storage.readChoices() == nil)
        recorder.configure(enabled: true, captureChoices: true)
        recorder.sample(first: "首选", chosen: "次选", rank: 2, kind: .full, context: false)
        recorder.forget("首选")
        recorder.flush()
        #expect(try journal.storage.readChoices() == nil)
        #expect(try journal.storage.read() == nil)
    }

    @Test func forgetDoesNotOverwriteDamagedChoices() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let broken = Data("{".utf8)
        try journal.storage.withExclusiveAccess { try journal.storage.writeChoices(broken) }
        #expect(throws: DiagnosticsError.self) { try journal.updateChoices(forgetting: "测试") }
        #expect(try journal.storage.readChoices() == broken)
    }

    @MainActor @Test func clearDropsPreviouslySavedAndPendingDataButAcceptsNewEvents() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let recorder = UsageRecorder(directory: root)
        recorder.configure(enabled: true, captureChoices: true)
        recorder.record(.expanded)
        recorder.sample(first: "首选", chosen: "次选", rank: 2, kind: .full, context: false)
        recorder.flush()
        recorder.record(.expanded)
        recorder.sample(first: "首选", chosen: "另选", rank: 3, kind: .full, context: false)
        try await recorder.clear(onlyChoices: true)
        #expect(try await recorder.report().count(.expanded) == 2)
        #expect(try journal.storage.readChoices() == nil)
        recorder.record(.cancelled)
        recorder.sample(first: "首选", chosen: "另选", rank: 3, kind: .full, context: false)
        try await recorder.clear()
        recorder.flush()
        #expect(try journal.storage.read() == nil)
        #expect(try journal.storage.readChoices() == nil)
        recorder.record(.edited)
        let report = try await recorder.report()
        #expect(report.count(.edited) == 1)
        #expect(report.count(.cancelled) == 0)
        #expect(report.count(.expanded) == 0)
        #expect(try await recorder.choices().isEmpty)
    }
}
