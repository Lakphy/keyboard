import SwiftUI

public struct PreferencesView: View {
    private enum Pane { case input, phrases, diagnostics }
    @Bindable private var store: PreferenceStore
    @State private var pane = Pane.input
    @State private var confirmingReset = false
    @State private var confirmingFeatures = false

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
            if store.canEnableAllLocalFeatures {
                Section {
                    HStack {
                        Text("本机学习、联想与诊断")
                        Spacer()
                        Button("全部开启…") { confirmingFeatures = true }
                    }
                }
            }
            Section {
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
                    if !store.showPredictions {
                        Text("联想已暂停。开启「上屏后显示联想词」后才会使用千问。")
                    } else if !store.qwenAvailable {
                        Text("内置千问组件不完整，当前使用基础候选。请重新安装完整的 keyboard。")
                    } else {
                        Text("用最近上屏的最多 48 个汉字和候选词，在本机优化同音词、简拼、纠错和联想。")
                    }
                }
            } header: {
                Text("拼音")
            } footer: {
                if store.showPredictions, store.localQwenEnabled, store.qwenAvailable, let status = store.qwenStatus {
                    Text(status)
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
                    Text("在本机以明文记录已确认的选词、拼音和中文搭配，用于排序和联想。关闭后暂停全部个人学习，保留已有记录。")
                }
                Toggle(isOn: $store.persistTopics) {
                    Text("跨会话记住不同语境的选词偏好")
                    Text("在本机保存最多 2,048 个词的主题特征。30 天未更新的偏好会过期，关闭此项会删除主题文件。")
                }
                .disabled(!store.learningEnabled && !store.persistTopics)
                Toggle(isOn: $store.enhancedLearning) {
                    Text("增强个人学习")
                    Text("从选词、改选和退格中学习搭配。本机以明文保存最长 6 个汉字的词和新词拼音，另存拼写和前文的摘要。关闭此项会删除增强学习和场景记录。")
                }
                .disabled(!store.learningEnabled && !store.enhancedLearning)
                Toggle(isOn: $store.separateScenarios) {
                    Text("按应用场景学习")
                    Text("普通选词习惯仍在应用间共享。额外参考聊天、开发、文档、浏览和邮件场景的偏好，不保存应用标识。关闭此项会删除场景记录。")
                }
                .disabled((!store.learningEnabled || !store.enhancedLearning) && !store.separateScenarios)
                HStack {
                    Text("学习记录")
                    Spacer()
                    Button("清除…") { confirmingReset = true }
                        .disabled(store.clearLearning == nil)
                }
            } header: {
                Text("个性化")
            } footer: {
                Text("右键点按中文候选或联想词，可降低优先级或彻底删除该词。用户词库和学习记录仅保存在这台 Mac 上。")
            }
        }
        .formStyle(.grouped)
        .alert("开启全部本机学习、联想与诊断功能？", isPresented: $confirmingFeatures) {
            Button("取消", role: .cancel) {}
            Button("全部开启") { store.enableAllLocalFeatures() }
        } message: {
            Text("""
            自动学习会在这台 Mac 上以明文保存选词、拼音和搭配，同时开启跨会话偏好、增强学习和按应用场景学习。

            诊断统计保留 14 天。非首选的中文短词样例以明文保存，最近 7 天最多 100 对。

            同时开启上屏联想和本机千问增强。内置千问离线运行，后台预热期间可以照常输入。
            """)
        }
        .alert("清除学习记录？", isPresented: $confirmingReset) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) { store.clearLearning?() }
        } message: {
            Text("将删除本机的拼音选词、联想、跨会话偏好、增强学习和场景记录，并取消手动降权。此操作无法撤销。用户词库中的词条会保留，已删除的词仍会被屏蔽。")
        }
    }
}
