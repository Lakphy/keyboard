import Carbon
import Foundation

func fail(_ reason: String) -> Never {
    FileHandle.standardError.write(Data((reason + "\n").utf8))
    exit(1)
}

func source(_ id: String, includingDisabled: Bool = true) -> TISInputSource? {
    let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
    guard let results = TISCreateInputSourceList(filter, includingDisabled)?.takeRetainedValue(),
          CFArrayGetCount(results) > 0, let first = CFArrayGetValueAtIndex(results, 0) else { return nil }
    return Unmanaged<TISInputSource>.fromOpaque(first).takeUnretainedValue()
}

func string(_ source: TISInputSource, _ key: CFString) -> String {
    guard let property = TISGetInputSourceProperty(source, key) else { return "" }
    return Unmanaged<CFString>.fromOpaque(property).takeUnretainedValue() as String
}

func current() -> String {
    guard let selected = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return "" }
    return string(selected, kTISPropertyInputSourceID)
}

func enable(_ id: String) {
    guard source(id, includingDisabled: false) == nil else { return }
    guard let entry = source(id) else { fail("系统中未找到 \(id)。") }
    let status = TISEnableInputSource(entry)
    guard status == noErr else { fail("启用 \(id) 时系统返回 \(status)。") }
}

let identifier = "org.lakphy.inputmethod.keyboard"
let modeID = identifier + ".Pinyin"
let app = URL.homeDirectory.appending(path: "Library/Input Methods/keyboard.app", directoryHint: .isDirectory)
let action = CommandLine.arguments.dropFirst().first ?? "--status"
// Opt-in integration check only. Registration and installation never select a source.
if action == "--select" {
    let targets = ["keyboard": modeID, "apple": "com.apple.inputmethod.SCIM.ITABC", "abc": "com.apple.keylayout.ABC"]
    guard CommandLine.arguments.count == 3, let id = targets[CommandLine.arguments[2]],
          let target = source(id, includingDisabled: false) else {
        fail("请指定已启用的输入源 keyboard、apple 或 abc。")
    }
    let previous = current()
    let result = TISSelectInputSource(target)
    guard result == noErr else { fail("无法切换到 \(id)，系统返回 \(result)。") }
    for _ in 0..<30 where current() != id { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) }
    guard current() == id else { fail("系统保留了 \(current())。") }
    print("\(previous) → \(current())")
    exit(0)
}
guard ["--status", "--enable", "--register"].contains(action) else {
    fail("参数须为 --status、--register 或 --enable。")
}

let before = current()
print("当前输入源 \(before)")
if action != "--status" {
    guard Bundle(url: app)?.bundleIdentifier == identifier else { fail("请先运行 make install。") }
    let status = TISRegisterInputSource(app as CFURL)
    guard status == noErr else { fail("输入源注册失败，系统返回 \(status)。") }
    guard source(modeID) != nil else {
        fail("系统暂未列出 keyboard 的拼音模式。请注销并重新登录后检查输入法列表。")
    }
}
if action == "--enable" {
    // HIToolbox requires the input method to be enabled before its child mode.
    enable(identifier)
    enable(modeID)
}
if let entry = source(modeID) {
    let enabled = source(modeID, includingDisabled: false) != nil
    print("\(string(entry, kTISPropertyLocalizedName))  \(modeID)  \(enabled ? "已启用" : "已注册，未启用")")
    if action == "--enable" && !enabled { fail("系统尚未启用该输入模式。") }
} else {
    print("尚未注册 keyboard")
}
if action == "--status" {
    let apple = "com.apple.inputmethod.SCIM.ITABC"
    if source(apple, includingDisabled: false) != nil { print("Apple 简体拼音仍已启用") }
}
if before != current() { print("当前输入源已变为 \(current())。") }
