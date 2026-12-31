import AppKit
import InputMethodKit
import KeyboardPinyin
import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var server: IMKServer?
    private var preview: Preview?
    private let bundle = Bundle.main
    private let arguments = CommandLine.arguments
    private var setupWindow: NSWindow?
    private var setup: InputSourceSetup?
    private var isAssistant: Bool { bundle.bundleIdentifier == "org.lakphy.keyboard" }
    private var isTrial: Bool {
        isAssistant || arguments.contains("--preview")
            || bundle.bundleURL.deletingLastPathComponent().lastPathComponent != "Input Methods"
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        createMenus()
        if !isAssistant && arguments.contains("--check-qwen") {
            Task { @MainActor in
                do { try await verifyQwen(); exit(0) }
                catch { print(error.localizedDescription); exit(1) }
            }
            return
        }
        if isAssistant && arguments.contains("--check") {
            Task { @MainActor in
                await verifyAssistant()
                NSApp.terminate(nil)
            }
            return
        }
        if isAssistant && !arguments.contains("--preview") {
            showSetup()
            return
        }
        guard loadRuntime() else { NSApp.terminate(nil); return }
        if arguments.contains("--check") {
            Task { @MainActor in
                await verifyBundle()
                NSApp.terminate(nil)
            }
        } else if isTrial {
            NSApp.setActivationPolicy(.regular)
            showPreview()
        } else {
            startServer()
        }
    }

    private var serviceURL: URL {
        bundle.bundleURL.appending(path: "Contents/Helpers/keyboard.app", directoryHint: .isDirectory)
    }

    // The installer never starts IMK or a second writer for the learning files.
    @objc private func showSetup() {
        if setupWindow == nil {
            let destination = URL.homeDirectory.appending(path: "Library/Input Methods/keyboard.app", directoryHint: .isDirectory)
            let model = InputSourceSetup(files: InputMethodFiles(source: serviceURL, destination: destination))
            setup = model
            let root = SetupView(setup: model, preview: { [weak self] in self?.showPreview() },
                                 finish: { [weak self] in self?.setupWindow?.performClose(nil) })
            let window = NSWindow(contentViewController: NSHostingController(rootView: root))
            window.title = "keyboard"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            setupWindow = window
        }
        setupWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc private func showPreview() {
        guard loadRuntime() else { return }
        if preview == nil {
            preview = Preview(onReturn: isAssistant ? { [weak self] in self?.showSetup() } : nil)
        }
        preview?.show()
    }

    private func loadRuntime() -> Bool {
        if Runtime.shared != nil { return true }
        let resources = isAssistant ? Bundle(url: serviceURL) : bundle
        do {
            guard let resources else { throw CocoaError(.fileReadNoSuchFile) }
            let url = resources.url(forResource: "pinyin", withExtension: "kbd")
                ?? URL(filePath: "build/pinyin.kbd", relativeTo: URL.currentDirectory())
            Runtime.shared = try Runtime(lexicon: Lexicon(url: url), testMode: arguments.contains("--check"),
                                         preview: isTrial, resources: resources)
            return true
        } catch {
            Runtime.log.fault("Failed to open built-in lexicon")
            if isTrial && !arguments.contains("--check") {
                let alert = NSAlert()
                alert.messageText = "无法打开内置词库"
                alert.informativeText = "请重新下载完整的 keyboard 应用后再试。"
                alert.runModal()
            }
            return false
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if isAssistant { showSetup() }
        return true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { setup?.busy != true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        setup?.busy == true ? .terminateCancel : .terminateNow
    }

    private func startServer() {
        guard let connection = bundle.object(forInfoDictionaryKey: "InputMethodConnectionName") as? String,
              let identifier = bundle.bundleIdentifier else {
            fatalError("缺少输入法标识")
        }
        server = IMKServer(name: connection, bundleIdentifier: identifier)
        precondition(server != nil, "输入法服务启动失败")
        Runtime.log.info("Input method server started")
        if !isTrial {
            DistributedNotificationCenter.default().addObserver(self, selector: #selector(receiveSettingsRequest(_:)),
                name: .keyboardSettingsRequested, object: nil)
        }
    }

    @objc private func receiveSettingsRequest(_ notification: Notification) {
        if MacKeyboardSources().state == .selected { Runtime.shared.showSettings() }
    }

    // Validate the real signed payload and the preview's resource lookup without
    // registering, selecting, or writing into the user's Input Methods folder.
    private func verifyAssistant() async {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = InputMethodFiles(source: serviceURL, destination: root.appending(path: "keyboard.app"))
        do {
            try await Task.detached {
                try files.install(expected: .missing)
                guard try files.state() == .current else { throw SetupFailure("复制后的输入法校验失败。") }
            }.value
            guard loadRuntime(), !Runtime.shared.engine.learningEnabled, !Runtime.shared.diagnostics.enabled,
                  Runtime.shared.predictor == nil, PinyinEngine.hasEmojiData,
                  Runtime.shared.engine.convert("nihao").candidates.first?.text == "你好" else {
                throw SetupFailure("独立试打未通过。")
            }
            print("安装助手签名、临时目录安装和独立试打通过")
        } catch {
            print(error.localizedDescription)
            exit(1)
        }
    }

    /// Run from an installed copy, without starting IMK or touching a real
    /// profile. Use the production predictor selection and default preferences.
    private func verifyQwen() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        guard let url = bundle.url(forResource: "pinyin", withExtension: "kbd") else {
            throw SetupFailure("缺少内置词库。")
        }
        let start = ContinuousClock.now
        let runtime = try Runtime(lexicon: Lexicon(url: url), testDirectory: directory)
        let model = LocalQwen.shared
        defer {
            model.stop()
            runtime.flushLearning()
            runtime.diagnostics.flush()
        }
        let settings = runtime.preferences
        guard settings.localQwenEnabled, settings.showPredictions, settings.qwenAvailable,
              runtime.predictor === model, model.state == .warming else {
            throw SetupFailure("内置千问没有在空白配置下自动预热。")
        }
        let editor = TrialEditor(frame: NSRect(x: 0, y: 0, width: 800, height: 100))
        runtime.panel.ignoresMouseEvents = true
        runtime.panel.alphaValue = 0.001
        let session = InputSession(client: editor, runtime: runtime, deferPresentation: true)
        defer { session.hide() }
        for key in "nihao" {
            guard session.send(.character(key)) else { throw SetupFailure("预热时漏键。") }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard session.send(.space), editor.string == "你好", !editor.hasMarkedText() else {
            throw SetupFailure("预热时基础拼音上屏失败。")
        }
        print("空白配置默认开启千问，nihao 上屏为你好，耗时含初始化与键间隔", start.duration(to: .now))
        while model.state == .warming && ContinuousClock.now < start + .seconds(80) {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard model.isReady else { throw SetupFailure("内置千问启动失败。") }
        let ready = start.duration(to: .now)
        let row = await model.predict(after: "我正在修改桌面", candidates: ["了", "的", "北京", "背景", "编辑"],
                                      timeout: .seconds(1))
        guard let correct = row.firstIndex(of: "背景"), let other = row.firstIndex(of: "北京"), correct < other else {
            throw SetupFailure("内置模型实际评分失败。")
        }
        print("千问在本机就绪，耗时含初始化", ready, "，桌面语境中背景排在北京前面")
        settings.localQwenEnabled = false
        guard runtime.predictor == nil, model.state == .idle else {
            throw SetupFailure("关闭千问后仍在使用模型。")
        }
        print("关闭千问后已停止增强")
    }

    private func verifyBundle() async {
        func check(_ condition: Bool, line: Int = #line) {
            if !condition {
                print("应用自检失败，main.swift 第 \(line) 行。")
                exit(1)
            }
        }
        let name = bundle.object(forInfoDictionaryKey: "InputMethodServerControllerClass") as? String ?? ""
        check(Runtime.shared.engine.predictions(after: "今天", limit: 1) == ["天气"])
        check(Runtime.shared.engine.predictions(after: "周末", limit: 1) == ["愉快"])
        check(Runtime.shared.engine.predictions(after: "你最近", limit: 9).contains("怎么样"))
        for (history, target) in [("想去", "北京"), ("桌面", "背景"), ("修改", "编辑")] {
            check(Runtime.shared.engine.convert("bj", preceding: history, afterDeletion: false)
                .candidates.first?.text == target)
        }
        check(name == NSStringFromClass(KeyboardInputController.self))
        check(NSClassFromString(name) != nil)
        startServer()
        let trial = Preview()
        let editor = trial.editor
        let panel = Runtime.shared.panel
        panel.alphaValue = 0.001
        panel.ignoresMouseEvents = true
        trial.window.contentView?.layoutSubtreeIfNeeded()
        trial.window.makeFirstResponder(editor)
        editor.sample("kaixin")
        check(editor.hasMarkedText())
        check(panel.frame.width > 100 && panel.frame.height >= 25)
        print("IMKServer、控制器类与预编辑通过，候选窗尺寸 \(panel.frame.size)")
        // Exercise the real SwiftUI render cycle before and after clearing the
        // old rows. A synchronous smoke test misses late ForEach evaluations.
        for i in 0..<48 {
            editor.session.send(.cancel)
            editor.string = ""
            editor.sample(i.isMultiple(of: 2) ? "kaixin" : "jsj")
            if i.isMultiple(of: 3) {
                editor.session.send(.toggleExpansion)
                check(panel.frame.height > 45)
                editor.session.send(.page(1))
                editor.session.send(.page(-1))
            }
            panel.contentView?.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(18))
            let expected: String
            switch i % 4 {
            case 0: editor.session.send(.space); expected = "开心"
            case 1: editor.session.send(.character("1")); expected = "计算机"
            case 2: editor.session.send(.cancel); expected = ""
            default: editor.session.send(.enter); expected = i.isMultiple(of: 3) ? "计算机" : "jsj"
            }
            try? await Task.sleep(for: .milliseconds(18))
            check(editor.string == expected && !editor.hasMarkedText() && !panel.isVisible)
        }
        print("48 轮跨帧测试通过，覆盖展开、翻页、空格、数字选词、取消和回车")
        check(bundle.url(forResource: "english", withExtension: "txt") != nil)
        editor.string = ""
        for (c, code, flags) in [("H", UInt16(4), NSEvent.ModifierFlags.shift), ("e", 14, []), ("l", 37, [])] {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, characters: c,
                charactersIgnoringModifiers: c.lowercased(), isARepeat: false, keyCode: code) else { exit(1) }
            check(editor.session.handle(event))
        }
        try? await Task.sleep(for: .milliseconds(40))
        check(editor.string == "Hel" && editor.hasMarkedText() && panel.isVisible)
        check(editor.session.composition.candidates.prefix(3).map(\.text) == ["Hel", "Hello", "Help"])
        check(editor.session.send(.character("2")))
        check(editor.string == "Hello" && !editor.hasMarkedText())
        check(editor.session.send(.character("n")) && !editor.session.composition.isWordCompletion)
        editor.session.send(.cancel)
        print("Shift 英文联想、数字补全与返回拼音通过")
        editor.string = ""
        editor.sample("hel")
        check(editor.session.composition.candidates.prefix(4).map(\.text) == ["合理", "荷兰", "河流", "hello"])
        check(editor.session.send(.character("4")))
        check(editor.string == "hello" && !editor.hasMarkedText())
        for (input, expected) in [("women", "我们"), ("hello", "hello"), ("jsj", "计算机")] {
            editor.string = ""
            editor.sample(input)
            check(editor.session.send(.space))
            check(editor.string == expected && !editor.hasMarkedText())
        }
        print("小写中英混排、数字选词、拼音首选与英文空格确认通过")
        check(Runtime.shared.engine.strokes != nil)
        for input in ["unnzzsh", "unxzzsh"] {
            editor.string = ""
            editor.sample(input)
            check(editor.session.send(.space))
            check(editor.string == "字" && !editor.hasMarkedText())
        }
        print("离线笔画输入、通配与空格选词通过")
        check(PinyinEngine.hasEmojiData)
        editor.string = ""
        editor.sample("shengrikuaile")
        check(editor.session.composition.candidates.prefix(3).map(\.text) == ["生日快乐", "🎂", "🎉"])
        check(editor.session.send(.toggleExpansion))
        check(editor.session.send(.categorize(.emoji)))
        let all = editor.session.composition.candidates
        check(all.count == 3972)
        let hand = "🫱🏻‍🫲🏿"
        check(editor.session.send(.select(all.firstIndex { $0.text == hand } ?? -1)))
        check(editor.string.utf8.elementsEqual(hand.utf8))
        print("Emoji 排序、全量浏览与混合肤色序列上屏通过")
    }

    private func createMenus() {
        let bar = NSMenu()
        let app = NSMenu(title: "keyboard")
        bar.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = app
        if !isTrial {
            app.addItem(withTitle: "keyboard 设置…", action: #selector(settings), keyEquivalent: ",").target = self
        }
        if isAssistant {
            app.addItem(withTitle: "安装与使用…", action: #selector(showSetup), keyEquivalent: "1").target = self
            app.addItem(withTitle: "独立试打…", action: #selector(showPreview), keyEquivalent: "2").target = self
        }
        if isTrial {
            app.addItem(.separator())
            app.addItem(withTitle: "退出 keyboard", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        }
        let edit = NSMenu(title: "编辑")
        bar.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = edit
        for (title, action, key) in [("撤销", "undo:", "z"), ("重做", "redo:", "Z"), ("剪切", "cut:", "x"),
                                     ("拷贝", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        let window = NSMenu(title: "窗口")
        bar.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = window
        window.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.mainMenu = bar
    }

    @objc private func settings() { Runtime.shared.showSettings() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        isTrial && !arguments.contains("--check") && !arguments.contains("--check-qwen")
    }
    func applicationWillTerminate(_ notification: Notification) {
        Runtime.shared?.flushLearning()
        Runtime.shared?.diagnostics.flush()
    }
}

let application = NSApplication.shared
let appDelegate = AppDelegate()
application.delegate = appDelegate
application.run()
