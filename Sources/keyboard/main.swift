import AppKit
import InputMethodKit
import KeyboardPinyin

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var server: IMKServer?
    private var preview: Preview?
    private let bundle = Bundle.main
    private let arguments = CommandLine.arguments
    private var isTrial: Bool {
        arguments.contains("--preview") || !bundle.bundleURL.deletingLastPathComponent().path.hasSuffix("/Input Methods")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let url = bundle.url(forResource: "pinyin", withExtension: "kbd")
            ?? URL(filePath: "build/pinyin.kbd", relativeTo: URL.currentDirectory())
        do {
            Runtime.shared = try Runtime(lexicon: Lexicon(url: url), testMode: arguments.contains("--check"),
                                         diagnosticsAllowed: !isTrial)
        } catch {
            Runtime.log.fault("Failed to open built-in lexicon")
            NSApp.terminate(nil)
            return
        }
        createMenus()
        if arguments.contains("--check") {
            Task { @MainActor in
                await verifyBundle()
                NSApp.terminate(nil)
            }
        } else if isTrial {
            NSApp.setActivationPolicy(.regular)
            preview = Preview()
            preview?.show()
        } else {
            startServer()
        }
    }

    private func startServer() {
        guard let connection = bundle.object(forInfoDictionaryKey: "InputMethodConnectionName") as? String,
              let identifier = bundle.bundleIdentifier else {
            fatalError("缺少输入法标识")
        }
        server = IMKServer(name: connection, bundleIdentifier: identifier)
        precondition(server != nil, "输入法服务启动失败")
        Runtime.log.info("Input method server started")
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
        app.addItem(withTitle: "keyboard 设置…", action: #selector(settings), keyEquivalent: ",").target = self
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
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { isTrial && !arguments.contains("--check") }
    func applicationWillTerminate(_ notification: Notification) {
        Runtime.shared?.flushLearning()
        Runtime.shared?.diagnostics.flush()
    }
}

let application = NSApplication.shared
let appDelegate = AppDelegate()
application.delegate = appDelegate
application.run()
