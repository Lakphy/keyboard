import SwiftUI
import UniformTypeIdentifiers

/// A snapshot of aggregate counters. Text examples use a separate callback
/// and are never loaded as part of a refresh or export.
public struct DiagnosticsReport: Sendable {
    public struct Metric: Sendable {
        public let label: String
        public let value: String

        public init(label: String, value: String) {
            self.label = label
            self.value = value
        }
    }

    public let summary: String
    public let json: Data
    public let metrics: [Metric]

    public init(summary: String, json: Data, metrics: [Metric] = []) {
        self.summary = summary
        self.json = json
        self.metrics = metrics
    }
}

private struct DiagnosticsDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let json: Data

    init(report: DiagnosticsReport) {
        json = report.json
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        json = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: json)
    }
}

struct DiagnosticsView: View {
    @Bindable var store: PreferenceStore
    @State private var report: DiagnosticsReport?
    @State private var busy = false
    @State private var notice: String?
    @State private var exporting = false
    @State private var showingChoices = false
    @State private var clearingChoices = false
    @State private var clearingAll = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Toggle(isOn: $store.diagnosticsEnabled) {
                        Text("在本机统计使用情况")
                        Text("汇总选词、联想和耗时，保留 14 天。不含文字和按键，安全输入时暂停。")
                    }
                    choices
                } footer: {
                    Text("数据不会自动上传。关闭统计后保留已有统计，删除选词样例。")
                }
                overview
            }
            .formStyle(.grouped)
            .disabled(busy || exporting)
            Divider()
            actions
        }
        .task { await refresh() }
        .sheet(isPresented: $showingChoices) {
            ChoiceExamples(store: store)
        }
        .alert("清除选词样例？", isPresented: $clearingChoices) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) {
                Task { await clear(choicesOnly: true) }
            }
        } message: {
            Text("只删除本机已保存的选词样例，使用统计和学习记录会保留。")
        }
        .alert("清除全部诊断数据？", isPresented: $clearingAll) {
            Button("取消", role: .cancel) {}
            Button("清除全部", role: .destructive) {
                Task { await clear(choicesOnly: false) }
            }
        } message: {
            Text("将删除本机的使用统计和选词样例。此操作无法撤销，用户词库、学习记录和已导出的文件会保留。")
        }
        .fileExporter(isPresented: $exporting, document: report.map(DiagnosticsDocument.init(report:)),
                      contentTypes: [.json], defaultFilename: "keyboard-使用统计") { result in
            switch result {
            case .success: notice = "使用统计已导出"
            case .failure(let error): store.reportDiagnosticsError(error.localizedDescription)
            }
        }
    }

    @ViewBuilder private var choices: some View {
        Toggle(isOn: $store.captureChoices) {
            Text("在本机以明文保存未选首项时的中文样例")
            Text("只存首项和所选词，不含拼音或前文。最近 7 天最多 100 对，关闭即清空。")
        }
        .disabled(!store.diagnosticsEnabled)
        HStack {
            Button("查看样例…", systemImage: "list.bullet") { showingChoices = true }
                .disabled(!store.captureChoices || store.loadChoices == nil)
            Spacer()
            Button("清除样例…") { clearingChoices = true }
                .disabled(!store.diagnosticsEnabled || store.clearChoices == nil)
        }
    }

    private var overview: some View {
        Section {
            if let report {
                if !report.metrics.isEmpty {
                    HStack(spacing: 0) {
                        ForEach(report.metrics.indices, id: \.self) { i in
                            if i > 0 { Divider() }
                            let metric = report.metrics[i]
                            VStack(spacing: 4) {
                                Text(metric.label).font(.callout).foregroundStyle(.secondary)
                                Text(metric.value).font(.title2.weight(.semibold)).monospacedDigit()
                                    .lineLimit(1).minimumScaleFactor(0.7)
                            }
                            .frame(maxWidth: .infinity)
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .padding(.vertical, 4)
                }
                if !report.summary.isEmpty {
                    Text(report.summary)
                        .monospacedDigit()
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            } else {
                Text(busy ? "正在读取统计…" : "暂时无法读取统计")
                    .foregroundStyle(.secondary)
            }
        } header: {
            HStack {
                Text("最近 14 天")
                Spacer()
                Button("刷新", systemImage: "arrow.clockwise") {
                    Task { await refresh() }
                }
                .buttonStyle(.borderless)
                .disabled(store.loadDiagnostics == nil)
            }
        }
    }

    private var actions: some View {
        HStack {
            Button("清除全部…") { clearingAll = true }
                .disabled(store.clearDiagnostics == nil)
            Spacer()
            if busy {
                ProgressView().controlSize(.small)
            } else {
                Text(notice ?? "导出不含选词样例")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("导出统计…", systemImage: "square.and.arrow.up") {
                Task { await refresh(forExport: true) }
            }
            .buttonStyle(.glassProminent)
            .disabled(store.loadDiagnostics == nil)
            .help("用 JSON 文件导出最新统计，不含任何选词样例")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .disabled(busy || exporting)
    }

    private func refresh(forExport: Bool = false) async {
        guard !busy, let load = store.loadDiagnostics else { return }
        busy = true
        notice = nil
        defer { busy = false }
        do {
            let snapshot = try await load()
            guard !Task.isCancelled else { return }
            report = snapshot
            exporting = forExport
        } catch {
            guard !Task.isCancelled else { return }
            report = nil
            store.reportDiagnosticsError(error.localizedDescription)
        }
    }

    private func clear(choicesOnly: Bool) async {
        guard !busy, let clear = choicesOnly ? store.clearChoices : store.clearDiagnostics else { return }
        busy = true
        notice = nil
        defer { busy = false }
        do {
            try await clear()
            notice = choicesOnly ? "选词样例已清除" : "诊断数据已清除"
            if !choicesOnly {
                report = nil
                report = try await store.loadDiagnostics?()
            }
        } catch {
            store.reportDiagnosticsError(error.localizedDescription)
        }
    }
}

private struct ChoiceExamples: View {
    let store: PreferenceStore
    @Environment(\.dismiss) private var dismiss
    @State private var examples: [String]?
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("选词样例").font(.headline)
            Text("最近 7 天的中文首项和实际选项。仅在本机查看，导出的统计不包含这些文字。")
                .font(.callout).foregroundStyle(.secondary)
            Group {
                if let errorMessage {
                    ContentUnavailableView("无法读取样例", systemImage: "exclamationmark.triangle",
                                           description: Text(errorMessage))
                } else if let examples {
                    if examples.isEmpty {
                        ContentUnavailableView("还没有样例", systemImage: "list.bullet")
                    } else {
                        List(examples.indices, id: \.self) { index in Text(examples[index]) }
                            .clipShape(.rect(cornerRadius: 12))
                    }
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                if let examples {
                    Text("共 \(examples.count) 对").foregroundStyle(.secondary)
                }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440, height: 360)
        .task {
            guard store.captureChoices, let load = store.loadChoices else { dismiss(); return }
            do { examples = try await load() }
            catch { errorMessage = error.localizedDescription }
        }
    }
}
