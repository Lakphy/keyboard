import SwiftUI

public struct PreferencesView: View {
    private enum Pane { case input, phrases }
    @Bindable private var store: PreferenceStore
    @State private var pane = Pane.input
    @State private var confirmingReset = false

    public init(store: PreferenceStore) {
        self.store = store
    }

    public var body: some View {
        VStack(spacing: 0) {
            Picker("设置", selection: $pane) {
                Label("输入", systemImage: "keyboard").tag(Pane.input)
                Label("用户词库", systemImage: "text.book.closed").tag(Pane.phrases)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.large)
            .frame(width: 240)
            .padding(.vertical, 12)

            switch pane {
            case .input:
                inputOptions
            case .phrases:
                PhraseLibraryView(store: store)
            }
        }
        .frame(minWidth: 520, idealWidth: 590, minHeight: 420, idealHeight: 500)
        .alert("keyboard", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) {
            Button("好") { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "")
        }
    }

    private var inputOptions: some View {
        Form {
            Section("拼音") {
                Picker(selection: $store.fixedPageSize) {
                    Text("自动").tag(Optional<Int>.none)
                    ForEach(5...9, id: \.self) { count in
                        Text("\(count)").tag(Optional(count))
                    }
                } label: {
                    Text("候选字数")
                    if store.automaticSizing {
                        Text("根据可用宽度自动调整，每页最多显示 9 个。")
                    } else {
                        Text("所选数字为每页上限，词条较长时会减少显示数量。")
                    }
                }
                .pickerStyle(.menu)
                Toggle(isOn: $store.chinesePunctuation) {
                    Text("使用中文标点符号")
                    Text("将逗号、句号等转换为中文标点。")
                }
            }

            Section {
                Button {
                    pane = .phrases
                } label: {
                    HStack {
                        Label("用户词库", systemImage: "text.book.closed")
                        Spacer()
                        Text("\(store.phrases.count) 条").foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.caption.bold()).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Toggle(isOn: $store.learningEnabled) {
                    Text("自动学习选词习惯")
                    Text("记录手动确认的候选词及其拼音。关闭后，学习记录不参与排序。")
                }
                HStack {
                    Text("学习记录")
                    Spacer()
                    Button("清除…") { confirmingReset = true }
                        .disabled(store.clearLearning == nil)
                }
            } header: {
                Text("个性化")
            } footer: {
                Text("用户词库和学习记录仅保存在这台 Mac 上。")
            }
        }
        .formStyle(.grouped)
        .alert("清除学习记录？", isPresented: $confirmingReset) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) { store.clearLearning?() }
        } message: {
            Text("此操作无法撤销。用户词库中的词条会保留。")
        }
    }
}
