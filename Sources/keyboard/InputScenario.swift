import KeyboardPinyin

extension InputScenario {
    // Only the IMK client's coarse category leaves this call. Never inspect
    // window titles, document URLs or other processes to guess an unknown app.
    static func classify(_ bundleIdentifier: String?) -> Self {
        guard let bundleIdentifier else { return .general }
        switch bundleIdentifier.lowercased() {
        case "com.apple.ichat", "com.apple.mobilesms", "com.tencent.xinwechat", "com.tencent.qq",
             "com.tinyspeck.slackmacgap", "ru.keepcoder.telegram", "com.hnc.discord",
             "com.microsoft.teams2", "com.larksuite.lark", "com.electron.lark":
            return .chat
        case "com.apple.dt.xcode", "com.microsoft.vscode", "com.microsoft.vscodeinsiders",
             "com.apple.terminal", "com.googlecode.iterm2", "com.openai.codex",
             "com.todesktop.230313mzl4w4u92", "dev.zed.zed", "com.jetbrains.intellij",
             "com.jetbrains.pycharm", "com.jetbrains.webstorm", "com.jetbrains.goland":
            return .development
        case "com.apple.textedit", "com.apple.iwork.pages", "com.apple.notes",
             "com.microsoft.word", "notion.id", "md.obsidian", "abnerworks.typora":
            return .document
        case "com.apple.safari", "com.apple.safaritechnologypreview", "com.google.chrome",
             "org.mozilla.firefox", "com.microsoft.edgemac", "company.thebrowser.browser",
             "com.brave.browser", "company.thebrowser.dia":
            return .browser
        case "com.apple.mail", "com.microsoft.outlook", "org.mozilla.thunderbird",
             "com.readdle.smartemail-macos":
            return .mail
        default:
            return .general
        }
    }
}
