import SwiftUI

public struct PreferencesView: View {
    private enum Pane { case input, phrases, diagnostics }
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
                if store.loadDiagnostics != nil { Label("诊断", systemImage: "chart.bar").tag(Pane.diagnostics) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.large)
            .frame(width: 360)
            .padding(.vertical, 12)

            switch pane {
            case .input:
                inputOptions
            case .phrases:
                PhraseLibraryView(store: store)
            case .diagnostics:
                DiagnosticsView(store: store)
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
                Toggle(isOn: $store.correctionEnabled) {
                    Text("拼音自动纠错")
                    Text("拼错时提供纠正后的中文候选。直接按回车可输入原拼写。")
                }
                Toggle(isOn: $store.showPredictions) {
                    Text("上屏后显示联想词")
                    Text("点按联想词，或按 Tab 后用数字键选词。按 Esc 收起。")
                }
                Toggle(isOn: $store.localQwenEnabled) {
                    Text("本机千问增强")
                    Text(store.qwenAvailable
                         ? "将最近上屏的最多 48 个汉字和候选词交给本机千问进程，优化续词联想。无需联网。"
                         : "需先安装本机千问组件。未安装时使用内置引擎。")
                }
                .disabled(!store.localQwenEnabled && (!store.qwenAvailable || !store.showPredictions))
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
                    Text("在本机记录确认的拼音选词和连续上屏的中文搭配，用于排序和联想。关闭后保留记录，停止学习和使用。")
                }
                Toggle(isOn: $store.persistTopics) {
                    Text("跨会话记住不同语境的选词偏好")
                    Text("参考本机已有的续词记录，并额外保存最多 256 个词的主题特征。主题偏好 30 天未更新会过期，关闭此项会删除主题文件。")
                }
                .disabled(!store.learningEnabled && !store.persistTopics)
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
            Text("将删除本机的拼音选词、联想记录和跨会话偏好。此操作无法撤销，用户词库中的词条会保留。")
        }
    }
}
