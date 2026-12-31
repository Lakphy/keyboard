import SwiftUI
import UniformTypeIdentifiers

private struct PhraseDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.tabSeparatedText]
    let phrases: [UserPhrase]

    init(phrases: [UserPhrase]) { self.phrases = phrases }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw PhraseError.encoding }
        phrases = try PhraseFile.merge(data, into: []).0
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: PhraseFile.export(phrases))
    }
}

struct PhraseLibraryView: View {
    private struct Search: Equatable {
        let query: String
        let count: Int
    }

    let store: PreferenceStore
    @State private var query = ""
    @State private var matches: [UserPhrase] = []
    @State private var selection: Set<UserPhrase> = []
    @State private var editing: UserPhrase?
    @State private var showingEditor = false
    @State private var confirmingDelete = false
    @State private var importing = false
    @State private var exporting = false
    @State private var report: ImportReport?

    private var rows: [UserPhrase] { query.isEmpty ? store.phrases : matches }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                searchField
                Button("添加词条", systemImage: "plus") { edit(nil) }
                    .buttonStyle(.glassProminent)
                    .disabled(store.isUpdating)
            }
            .controlSize(.large)
            table
            HStack {
                Button("编辑", systemImage: "pencil") { edit(selection.first) }
                    .disabled(selection.count != 1)
                Button("删除", systemImage: "trash") { confirmingDelete = true }
                    .disabled(selection.isEmpty)
                Spacer()
                if store.isUpdating {
                    ProgressView().controlSize(.small)
                } else {
                    Text(query.isEmpty ? "共 \(rows.count) 条" : "找到 \(rows.count) 条")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("导入…") { importing = true }
                    .help("导入 UTF-8 文本，使用制表符分隔拼音和词条。也可导入带拼音的 Rime 词库。")
                Button("导出…") { exporting = true }
                    .disabled(store.phrases.isEmpty)
                    .help("导出全部词条为 TSV 文件")
            }
            .disabled(store.isUpdating)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
        .padding(.top, 6)
        .sheet(isPresented: $showingEditor) {
            PhraseEditor(store: store, original: editing) { saved in
                query = ""
                selection = [saved]
            }
        }
        .alert("删除选中的 \(selection.count) 个词条？", isPresented: $confirmingDelete) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { remove() }
        } message: {
            Text("此操作无法撤销。")
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.text, .tabSeparatedText, .yaml]) { result in
            Task { @MainActor in
                do {
                    report = try await store.importFile(result.get())
                    query = ""
                    selection.removeAll()
                } catch {
                    store.errorMessage = error.localizedDescription
                }
            }
        }
        .alert("导入完成", isPresented: Binding(
            get: { report != nil }, set: { if !$0 { report = nil } }
        )) {
            Button("好") { report = nil }
        } message: {
            Text(report?.message ?? "")
        }
        .fileExporter(isPresented: $exporting, document: PhraseDocument(phrases: store.phrases),
                      contentType: .tabSeparatedText, defaultFilename: "keyboard用户词库") { result in
            if case .failure(let error) = result { store.errorMessage = error.localizedDescription }
        }
    }

    private var searchField: some View {
        HStack {
            Image(systemName: "magnifyingglass")
            TextField("搜索词条或拼音", text: Binding(
                get: { query },
                set: { query = $0; selection.removeAll() }
            ))
                .textFieldStyle(.plain)
                .foregroundStyle(.primary)
            if !query.isEmpty {
                Button("清除搜索", systemImage: "xmark.circle.fill") {
                    query = ""
                    selection.removeAll()
                }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
            }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(.quaternary, in: Capsule())
        // The candidate menu can delete entries while this search is open.
        .onChange(of: store.phrases.count) { old, new in
            if new < old { selection.removeAll() }
        }
        .task(id: Search(query: query, count: store.phrases.count)) {
            guard !query.isEmpty else { matches = []; return }
            // Wait for a pause in typing before scanning a large personal dictionary.
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .userInitiated) { [query, phrases = store.phrases] in
                let letters = (try? UserPhrase.normalize(query).filter { $0 != " " }) ?? ""
                return phrases.filter {
                    $0.text.localizedCaseInsensitiveContains(query) ||
                        (!letters.isEmpty && $0.compactCode.contains(letters))
                }
            }.value
            if !Task.isCancelled { matches = result }
        }
    }

    private var table: some View {
        Table(rows, selection: $selection) {
            TableColumn("词条", value: \.text)
            TableColumn("拼音", value: \.code)
        }
        .alternatingRowBackgrounds(rows.isEmpty ? .disabled : .enabled)
        .clipShape(.rect(cornerRadius: 12))
        .overlay {
            if store.phrases.isEmpty {
                ContentUnavailableView("还没有词条", systemImage: "text.book.closed",
                                       description: Text("添加常用的姓名、术语或短语，也可以导入词库。"))
            } else if rows.isEmpty {
                ContentUnavailableView("找不到词条", systemImage: "magnifyingglass")
            }
        }
        .contextMenu(forSelectionType: UserPhrase.self) { items in
            if items.count == 1 {
                Button("编辑…") { edit(items.first) }
            }
            if !items.isEmpty {
                Button("删除…", role: .destructive) {
                    selection = items
                    confirmingDelete = true
                }
            }
        } primaryAction: { items in
            if items.count == 1 { edit(items.first) }
        }
        .onDeleteCommand {
            if !selection.isEmpty { confirmingDelete = true }
        }
        .disabled(store.isUpdating)
    }

    private func edit(_ phrase: UserPhrase?) {
        editing = phrase
        showingEditor = true
    }

    private func remove() {
        Task { [deleting = selection] in
            do {
                try await store.remove(deleting)
                matches.removeAll { deleting.contains($0) }
                selection.removeAll()
            } catch { store.errorMessage = error.localizedDescription }
        }
    }
}

private struct PhraseEditor: View {
    let store: PreferenceStore
    let original: UserPhrase?
    let onSave: (UserPhrase) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var phrase = ""
    @State private var code = ""
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(original == nil ? "添加词条" : "编辑词条").font(.headline)
            Form {
                TextField("词条", text: $phrase, prompt: Text("例如，键盘"))
                TextField("拼音", text: $code, prompt: Text("例如，jian pan 或 jp"))
            }
            .textFieldStyle(.roundedBorder)
            Text(errorMessage ?? "用空格分隔音节后也能用首字母输入。例如，添加 jian pan 后可以输入 jp。用 v 代替 ü。")
                .font(.callout)
                .foregroundStyle(errorMessage == nil ? Color.secondary : .red)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(original == nil ? "添加" : "保存") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(phrase.isEmpty || code.isEmpty)
            }
        }
        .disabled(store.isUpdating)
        .padding(24)
        .frame(width: 370)
        .onAppear {
            phrase = original?.text ?? ""
            code = original?.code ?? ""
        }
    }

    private func save() {
        Task {
            do {
                let item = try UserPhrase(code: code, text: phrase)
                try await store.save(item, replacing: original)
                onSave(item)
                dismiss()
            } catch { errorMessage = error.localizedDescription }
        }
    }
}
