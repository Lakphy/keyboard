import AppKit
import Carbon.HIToolbox
import KeyboardPreferences
import SwiftUI

extension Notification.Name {
    static let keyboardSettingsRequested = Notification.Name("org.lakphy.keyboard.showSettings")
}

/// The test field deliberately uses macOS text input. Only the separate
/// preview window talks directly to the engine without installing it.
struct SetupView: View {
    let setup: InputSourceSetup
    let preview: () -> Void
    let finish: () -> Void
    @State private var showHelp = false
    @State private var showOptions = false
    @State private var sample = ""
    @FocusState private var typing: Bool

    private var ready: Bool { setup.action == .ready }
    private var enabled: Bool { ready || setup.action == .select }
    private var upgrading: Bool { setup.installation == .updateAvailable }
    private var completedSample: Bool { ready && sample.contains("你好") }
    private var sampleHint: String {
        if completedSample { return "现在可以退出助手，在其他 App 里打字了。" }
        if ready { return "在右侧输入 nihao，按空格选词。" }
        return "切换后，在任意输入框输入 nihao，再按空格。"
    }
    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    private var status: String {
        if setup.busy { return setup.action == .check ? "正在检查…" : "正在处理…" }
        switch setup.action {
        case .check: return "待检查"
        case .install: return "尚未安装"
        case .update, .switchBeforeUpdate: return "有新版本"
        case .enable: return "已安装 · 未启用"
        case .select: return "已启用 · 未切换"
        case .ready: return "正在使用"
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 76, height: 76).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text("keyboard").font(.system(size: 29, weight: .bold, design: .rounded))
                Text("离线简体拼音输入法  ·  \(version)").foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 7) {
                if setup.busy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: ready ? "checkmark.circle.fill" : "circle.fill")
                        .font(ready ? .body : .system(size: 8))
                        .foregroundStyle(ready ? .green : .secondary)
                }
                Text(status).font(.callout.weight(.medium))
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(.quaternary.opacity(0.5), in: Capsule())
        }
    }

    private var installHint: String {
        switch setup.action {
        case .check: "检查本机的 keyboard 输入法和安装包。"
        case .install: "添加到当前账户的输入法列表，保留已有输入法。"
        case .switchBeforeUpdate: "正在使用旧版。更新前请先切换到其他输入法。"
        case .update: "备份旧版本，保留已有的词库、学习记录和设置。"
        case .enable: "文件已安装。启用后就能在菜单栏选择 keyboard。"
        case .select, .ready:
            setup.installation == .newerInstalled ? "已保留本机较新的版本。" : "已添加到当前账户，可在其他 App 中使用。"
        }
    }

    private var installButton: String {
        switch setup.action {
        case .check: "重新检查"
        case .switchBeforeUpdate: "切换到 ABC"
        case .update: "更新并启用"
        case .enable: "启用输入法"
        default: "安装并启用"
        }
    }

    private func step<Content: View>(_ number: Int, _ title: String, _ detail: String,
                                     done: Bool, active: Bool, @ViewBuilder trailing: () -> Content) -> some View {
        HStack(spacing: 16) {
            ZStack {
                if done {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 26)).foregroundStyle(.green)
                } else {
                    Circle().fill(active ? Color.accentColor : Color.secondary.opacity(0.12))
                    Text("\(number)").font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(active ? Color.white : .secondary)
                }
            }
            .frame(width: 27, height: 27)
            .accessibilityLabel(done ? "已完成" : "第 \(number) 步")
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).lineSpacing(2)
            }
            Spacer(minLength: 0)
            trailing().fixedSize()
        }
        .frame(minHeight: 48)
        .padding(.vertical, 15)
    }

    private func primary(_ title: String, _ action: InputSourceSetup.Action) -> some View {
        Button(title) { Task { await setup.perform(action) } }
            .controlSize(.large).buttonStyle(.glassProminent)
            .disabled(setup.busy)
    }

    private var steps: some View {
        VStack(spacing: 0) {
            step(1, upgrading ? "更新输入法" : enabled ? "输入法已启用" : "添加到系统输入法",
                 installHint, done: enabled, active: !enabled) {
                if setup.action == .switchBeforeUpdate && !setup.canSwitchToABC {
                    Text("Control + 空格").foregroundStyle(.secondary)
                } else if !enabled && (setup.action != .check || setup.message != nil) {
                    primary(installButton, setup.action)
                }
            }
            Divider().padding(.leading, 43)
            step(2, ready ? "已切换到 keyboard" : upgrading ? "更新后切回 keyboard" : "切换到 keyboard",
                 ready ? "按 Control + 空格切回上次使用的输入法。\n按 Control + Option + 空格切换到下一个输入法。"
                    : "在屏幕右上角的输入法菜单选择 keyboard。\n按 Control + 空格切回上次使用的输入法。",
                 done: ready, active: setup.action == .select) {
                if setup.action == .select { primary("切换到 keyboard", .select) }
            }
            Divider().padding(.leading, 43)
            step(3, completedSample ? "试打成功" : "打出第一句「你好」", sampleHint,
                 done: completedSample, active: ready) {
                if ready {
                    TextField("输入 nihao", text: $sample)
                        .focused($typing).textFieldStyle(.roundedBorder).controlSize(.large)
                        .frame(width: 196).accessibilityLabel("系统输入法试打")
                } else {
                    HStack(spacing: 7) {
                        Text("nihao").font(.body.monospaced())
                        Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                        Text("你好").fontWeight(.medium)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 9))
                }
            }
        }
        .padding(.horizontal, 22)
        .background(.background, in: .rect(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.quaternary, lineWidth: 0.5))
    }

    private func keyboardSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!
        if !NSWorkspace.shared.open(url) {
            setup.message = "请打开「系统设置 → 键盘 → 文字输入 → 编辑」，点 ＋ 添加 keyboard。"
        }
    }

    private var help: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("菜单栏里找不到 keyboard？").font(.headline)
            Text("先安装输入法，再到「系统设置 → 键盘 → 文字输入」点「编辑」。点 ＋，在「简体中文」下选中 keyboard 并添加。")
            Text("仍未出现时，注销 Mac 账户后重新登录。也可以按住 Control，连续按空格选择输入法。")
                .foregroundStyle(.secondary)
            HStack {
                Button("重新检查") {
                    showHelp = false
                    Task { await setup.check() }
                }
                Spacer()
                Button("打开键盘设置…") {
                    showHelp = false
                    keyboardSettings()
                }.buttonStyle(.glassProminent)
            }
        }
        .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        .padding(20).frame(width: 340)
    }

    @ViewBuilder private var notes: some View {
        if let message = setup.message {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange).textSelection(.enabled)
        } else if setup.needsLogin {
            Label("更新已安装。旧版仍在运行，请注销 Mac 账户后重新登录以使用新版。", systemImage: "arrow.clockwise")
        } else if setup.action == .install {
            HStack(spacing: 12) {
                Image(systemName: "hand.raised.fill").font(.title2).foregroundStyle(.tint)
                Text("内置千问，默认开启本机学习、诊断和千问增强。拼音、选词和部分短词样例会以明文保存在这台 Mac 上。")
                Spacer(minLength: 0)
                Button("调整选项…") { showOptions = true }.buttonStyle(.link).foregroundStyle(.tint)
                    .disabled(setup.busy)
                    .sheet(isPresented: $showOptions) { FirstRunOptions() }
            }
        } else if upgrading {
            Label("更新会保留原设置。没有保存过设置时，本机学习、诊断、明文短词样例和千问增强将默认开启。", systemImage: "hand.raised")
        } else if setup.action != .check {
            Label("在输入法菜单的「keyboard 设置…」里，可以调整学习、诊断和千问增强。", systemImage: "gearshape")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            steps
            notes.font(.callout).foregroundStyle(.secondary).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                .padding(.horizontal, 4)
            HStack(spacing: 12) {
                Button("独立试打", systemImage: "keyboard", action: preview)
                    .help("无需安装，试打内容不会写入学习记录")
                Button("安装帮助", systemImage: "questionmark.circle") { showHelp = true }
                    .popover(isPresented: $showHelp, arrowEdge: .top) { help }
                Spacer()
                if ready {
                    if !setup.needsLogin {
                        Button("keyboard 设置…", systemImage: "gearshape") {
                            // The input method owns the live settings and diagnostic recorder.
                            DistributedNotificationCenter.default().postNotificationName(
                                .keyboardSettingsRequested, object: nil, userInfo: nil, deliverImmediately: true)
                        }
                    }
                    Button("完成", action: finish).buttonStyle(.glassProminent)
                } else {
                    Button("打开键盘设置…", systemImage: "gearshape", action: keyboardSettings)
                }
            }
            .buttonStyle(.glass).controlSize(.large)
        }
        .padding(.horizontal, 28).padding(.bottom, 24).padding(.top, 12)
        .frame(width: 650)
        .task { await setup.check() }
        .onChange(of: ready) { _, value in if value { typing = true } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            setup.refreshSource()
        }
        .onReceive(DistributedNotificationCenter.default().publisher(for:
            Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String))) { _ in
            setup.refreshSource()
        }
        .onReceive(DistributedNotificationCenter.default().publisher(for:
            Notification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String))) { _ in
            setup.refreshSource()
        }
    }
}

private struct FirstRunOptions: View {
    @Environment(\.dismiss) private var dismiss
    @State private var store = PreferenceStore()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("本机学习与隐私").font(.title2.bold())
            Text("设置自动保存。安装后，仍可从输入法菜单中的「keyboard 设置…」调整或清除记录。")
                .foregroundStyle(.secondary)
            Form {
                Section {
                    Toggle("自动学习选词习惯", isOn: $store.learningEnabled)
                    Toggle("跨会话记住选词偏好", isOn: $store.persistTopics).disabled(!store.learningEnabled)
                    Toggle("增强个人学习", isOn: $store.enhancedLearning).disabled(!store.learningEnabled)
                    Toggle("按应用场景学习", isOn: $store.separateScenarios)
                        .disabled(!store.learningEnabled || !store.enhancedLearning)
                } footer: {
                    Text("本机明文保存已确认的拼音、词语和搭配，另存前文摘要。关闭自动学习会暂停记录和使用。")
                }
                Section {
                    Toggle("本机诊断统计", isOn: $store.diagnosticsEnabled)
                    Toggle("保留非首选中文样例", isOn: $store.captureChoices).disabled(!store.diagnosticsEnabled)
                } footer: {
                    Text("数字统计保留 14 天。另以明文保存首选和实际选中的短词，最多 7 天、100 对。")
                }
                Section {
                    Toggle("上屏后显示联想词", isOn: $store.showPredictions)
                    Toggle("本机千问增强", isOn: $store.localQwenEnabled)
                } footer: {
                    if !store.showPredictions {
                        Text("联想已暂停。开启「上屏后显示联想词」后才会使用千问。")
                    } else if LocalQwen.shared.isAvailable {
                        Text("内置千问会结合最多 48 个刚上屏的汉字和候选词，离线优化选词、纠错和联想。")
                    } else {
                        Text("内置千问组件不完整，将使用基础候选。请重新下载完整安装包。")
                    }
                }
            }
            .formStyle(.grouped)
            if let error = store.errorMessage { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("完成") { dismiss() }.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 526, height: 602)
    }
}
