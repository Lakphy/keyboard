// Foreground macOS benchmark. Only run after explicit user authorization.
// swiftc -O Tests/Regression/LatencyProbe.swift -o /path/to/probe
// /path/to/probe paired /absolute/empty.txt > run.tsv 2> run.err
//
// Open a dedicated, empty plain-text file in TextEdit first. Requires existing
// Accessibility, event-posting and Screen Recording permissions. Only window
// metadata is inspected. No screenshots, document text or app IDs are logged.
import AppKit
import ApplicationServices
import Carbon
import Foundation

private enum Failure: Error {
    case verification(Int), focus, wrongDocument, source, events, timeout, setup, restoration
}

private let apple = "com.apple.inputmethod.SCIM.ITABC"
private let keyboard = "org.lakphy.inputmethod.keyboard.Pinyin"
private let phrases = [
    ("nihao", "你好"), ("kaixin", "开心"), ("jsj", "计算机"), ("pingguogs", "苹果公司"),
    ("beijingdx", "北京大学"), ("zhongwenshuruf", "中文输入法"),
    ("jintiantianqihenhao", "今天天气很好"), ("woxihuanchipingguo", "我喜欢吃苹果")
]

private enum Mode: String {
    case paired, baseline, pilot, probe

    var rounds: Int {
        switch self {
        case .paired: 6
        case .baseline: 2
        case .pilot, .probe: 1
        }
    }

    func sources(round: Int) -> [String] {
        switch self {
        case .baseline, .probe: [keyboard]
        case .paired, .pilot: round % 2 == 1 ? [apple, keyboard] : [keyboard, apple]
        }
    }
}

private func timeNS() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
private func ms(_ start: UInt64) -> Double { Double(timeNS() - start) / 1e6 }
private func pause(_ duration: Int) {
    RunLoop.current.run(until: Date(timeIntervalSinceNow: Double(duration) / 1000))
}

private func attribute(_ obj: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(obj, key as CFString, &value) == .success else { return nil }
    return value
}

private func child(_ obj: AXUIElement, _ key: String) -> AXUIElement? {
    guard let value = attribute(obj, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
}

private func current() -> String {
    guard let item = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
          let prop = TISGetInputSourceProperty(item, kTISPropertyInputSourceID) else { return "" }
    return Unmanaged<CFString>.fromOpaque(prop).takeUnretainedValue() as String
}

private func selectSource(_ id: String) throws {
    let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
    guard let array = TISCreateInputSourceList(filter, false)?.takeRetainedValue(),
          CFArrayGetCount(array) > 0, let ref = CFArrayGetValueAtIndex(array, 0),
          TISSelectInputSource(Unmanaged<TISInputSource>.fromOpaque(ref).takeUnretainedValue()) == noErr
    else { throw Failure.source }
    pause(690)
    guard current() == id else { throw Failure.source }
}

private func isTest(_ window: AXUIElement, file: URL) -> Bool {
    guard let document = attribute(window, "AXDocument") as? String,
          let url = URL(string: document), url.isFileURL else { return false }
    return url.standardizedFileURL.path == file.path
}

@MainActor private final class Trial {
    let file: URL
    let te: NSRunningApplication
    let app: AXUIElement
    let window: AXUIElement
    let area: AXUIElement
    let origin: CGPoint
    let oldApp: NSRunningApplication
    let original: String
    let codes: [String: UInt16]
    var side = ""
    var round = 0
    var trial = ""
    var provider = ""

    init(path: String) throws {
        guard path.hasPrefix("/") else { throw Failure.wrongDocument }
        let file = URL(fileURLWithPath: path).standardizedFileURL
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              (attrs[.size] as? NSNumber)?.int64Value == 0 else { throw Failure.wrongDocument }
        self.file = file
        original = current()
        guard !original.isEmpty, AXIsProcessTrusted(), CGPreflightPostEventAccess(),
              CGPreflightScreenCaptureAccess(), let front = NSWorkspace.shared.frontmostApplication,
              let target = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit").first
        else { throw Failure.setup }
        oldApp = front
        te = target
        let proc = AXUIElementCreateApplication(target.processIdentifier)
        app = proc
        guard let list = attribute(proc, "AXWindows") as? [AXUIElement],
              let w = list.first(where: { isTest($0, file: file) }),
              let field = child(proc, "AXFocusedUIElement"),
              let owner = child(field, "AXWindow"), CFEqual(owner, w),
              attribute(field, "AXRole") as? String == "AXTextArea",
              attribute(field, "AXValue") as? String == "",
              let value = attribute(field, "AXPosition"), CFGetTypeID(value) == AXValueGetTypeID()
        else { throw Failure.wrongDocument }
        area = field
        window = w
        var start = CGPoint.zero
        guard AXValueGetValue(value as! AXValue, .cgPoint, &start) else { throw Failure.setup }
        origin = start
        var keys: [String: UInt16] = ["space": 49, "esc": 53, "up": 126, "down": 125, "switch": 49]
        let letters: [UInt16] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 11, 12, 13, 14, 15, 17, 16, 32, 34, 31, 35, 37, 38, 40, 45, 46]
        for (letter, code) in zip("asdfhgzxcvbqwertyuiopljknm", letters) { keys[String(letter)] = code }
        codes = keys
    }

    func checkFocus() throws {
        let system = AXUIElementCreateSystemWide()
        let foreground: Bool
        if let front = child(system, "AXFocusedApplication") {
            foreground = CFEqual(front, app)
        } else {
            // A dismissed system panel may leave AXFocusedApplication unavailable.
            foreground = te.isActive && child(system, "AXFocusedUIElement").map { CFEqual($0, area) } == true
        }
        guard foreground, let field = child(app, "AXFocusedUIElement"), CFEqual(field, area),
              let owner = child(field, "AXWindow"), CFEqual(owner, window), isTest(window, file: file)
        else { throw Failure.focus }
    }

    func text() throws -> String {
        // An absent reply during a marked-text replacement is not a text change.
        let start = timeNS()
        while true {
            var reply: CFTypeRef?
            let err = AXUIElementCopyAttributeValue(area, "AXValue" as CFString, &reply)
            if err == .success, let string = reply as? String { return string }
            guard ms(start) < 1000 && (err == .cannotComplete || err == .noValue || err == .failure)
            else { throw Failure.verification(#line) }
            usleep(600)
        }
    }

    func reset(_ expected: String) throws {
        try checkFocus()
        guard try text() == expected else { throw Failure.verification(#line) }
        if !expected.isEmpty {
            guard AXUIElementSetAttributeValue(area, "AXValue" as CFString, "" as CFString) == .success
            else { throw Failure.verification(#line) }
        }
        pause(55)
        guard try text().isEmpty else { throw Failure.verification(#line) }
    }

    @discardableResult func post(_ key: String) throws -> UInt64 {
        guard let code = codes[key],
              let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)
        else { throw Failure.events }
        down.flags = key == "switch" ? .maskControl : []
        up.flags = down.flags
        try checkFocus()
        let start = timeNS()
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return start
    }

    func emit(_ metric: String, _ index: Int, _ elapsed: Double, _ ok: Bool = true) {
        let row = [String(round), side, trial, metric, String(index), String(format: "%.6f", elapsed),
                   ok ? "ok" : "fail"].joined(separator: "\t")
        FileHandle.standardOutput.write(Data((row + "\n").utf8))
    }

    func waitFor(_ metric: String, _ index: Int, _ start: UInt64, _ predicate: () throws -> Bool) throws {
        while try !predicate() {
            if ms(start) > 1000 { emit(metric, index, ms(start), false); throw Failure.timeout }
            usleep(600)
        }
        let elapsed = ms(start)
        emit(metric, index, elapsed, elapsed < 1000)
        if elapsed >= 1000 { throw Failure.timeout }
    }

    func setup(_ id: String) throws {
        try checkFocus()
        if current() != id { try selectSource(id) } else { pause(690) }
        guard current() == id, try text().isEmpty else { throw Failure.source }
        side = id == apple ? "apple" : "keyboard"
        provider = id
        for _ in 0..<5 {
            if current() == id {
                for c in "nihao" { try post(String(c)); pause(55) }
                pause(100)
                let marked = try text()
                let verifiedPanel = (22...45).contains(panelHeight())
                let converted = marked == "ni hao"
                guard converted || marked.lowercased() == "nihao" else { throw Failure.source }
                try post("esc")
                pause(125)
                if converted, verifiedPanel, try text().isEmpty, current() == id {
                    try reset("")
                    return
                }
                let remaining = try text()
                if remaining.lowercased() == "nihao" { try reset(remaining) }
                guard try text().isEmpty else { throw Failure.verification(#line) }
            }
            try post("switch")
            pause(460)
        }
        throw Failure.source
    }

    func words(_ item: (String, String)) throws {
        try checkFocus()
        trial = item.0
        var prefix = ""
        for (index, c) in trial.enumerated() {
            let old = try text()
            guard old.replacingOccurrences(of: " ", with: "") == prefix else { throw Failure.verification(#line) }
            prefix.append(c)
            let start = try post(String(c))
            try waitFor(index == 0 ? "first" : "next", index, start) { try text() != old }
            pause(15)
            guard try text().replacingOccurrences(of: " ", with: "") == prefix else { throw Failure.verification(#line) }
        }
        let end = try post("space")
        try waitFor("commit", trial.count, end) { try text() == item.1 }
        try reset(item.1)
    }

    func panelHeight() -> CGFloat {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0) as? [[String: Any]] ?? []
        for w in windows {
            guard let pid = w["kCGWindowOwnerPID"] as? Int32,
                  let bounds = w["kCGWindowBounds"] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  abs(frame.minY - origin.y) < 75, abs(frame.minX - origin.x) < 60,
                  (85...480).contains(frame.width), (22...230).contains(frame.height) else { continue }
            if provider == apple && te.processIdentifier == pid { return frame.height }
            let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
            if (provider == keyboard && id == "org.lakphy.inputmethod.keyboard")
                || (provider == apple && (id == "com.apple.inputmethod.SCIM" || id.hasPrefix("com.apple.TextInputUI"))) {
                return frame.height
            }
        }
        return 0
    }

    func panel(_ word: String) throws {
        trial = word
        let settling = timeNS()
        while panelHeight() > 0, ms(settling) < 250 { try checkFocus(); pause(5) }
        guard panelHeight() == 0, let first = word.first else { throw Failure.setup }
        let start = try post(String(first))
        try waitFor("appear", 0, start) { (22...45).contains(panelHeight()) }
        pause(40)
        for c in word.dropFirst() { try post(String(c)); pause(32) }
        pause(75)
        guard try text().replacingOccurrences(of: " ", with: "") == word else { throw Failure.verification(#line) }
        let expand = try post("down")
        try waitFor("expand", 0, expand) { panelHeight() >= 100 }
        pause(75)
        let shrink = try post("up")
        try waitFor("collapse", 0, shrink) { (22...45).contains(panelHeight()) }
        pause(75)
        try post("esc")
        pause(85)
        try reset("")
    }

    func burst(_ item: (String, String)) throws {
        trial = item.0
        var first: UInt64 = 0
        for c in trial {
            let now = try post(String(c))
            if first == 0 { first = now }
            usleep(4000)
        }
        let last = try post("space")
        let interval = Double(last - first) / 1e6 / Double(trial.count)
        try waitFor("burst", trial.count, first) { try text() == item.1 }
        emit("interval", trial.count, interval)
        try reset(item.1)
    }

    private func restore() throws {
        // Don't steal focus from a user who switched away, or change that
        // application's input source. Restore only from this exact test field.
        try checkFocus()
        let sourceResult = Result {
            if current() != original { try selectSource(original) }
        }
        if oldApp != te {
            try checkFocus()
            guard !oldApp.isTerminated,
                  AXUIElementSetAttributeValue(AXUIElementCreateApplication(oldApp.processIdentifier),
                                               "AXFrontmost" as CFString, kCFBooleanTrue) == .success
            else { throw Failure.restoration }
            let start = timeNS()
            while !oldApp.isActive && ms(start) < 1000 { pause(10) }
            guard oldApp.isActive else { throw Failure.restoration }
        }
        try sourceResult.get()
    }

    func run(_ mode: Mode) throws {
        if !te.isActive {
            _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            _ = AXUIElementSetAttributeValue(app, "AXFrontmost" as CFString, kCFBooleanTrue)
            pause(480)
        }
        try checkFocus()
        let result = Result {
            FileHandle.standardOutput.write(Data("round\tside\tphrase\tmetric\tindex\tms\tstatus\n".utf8))
            for r in 1...mode.rounds {
                round = r
                for id in mode.sources(round: r) {
                    try setup(id)
                    for i in phrases.indices {
                        guard current() == id else { throw Failure.source }
                        try words(phrases[(i + r - 1) % phrases.count])
                    }
                    for word in ["shi", "nihao", "kaixin"] { try panel(word) }
                    for item in phrases.suffix(2) { try burst(item) }
                }
            }
        }
        try restore()
        try result.get()
    }
}

do {
    let args = CommandLine.arguments
    guard args.count == 3, let mode = Mode(rawValue: args[1]) else { throw Failure.setup }
    try Trial(path: args[2]).run(mode)
} catch {
    // A failed reset or restoration can happen after the final timed row.
    // Invalidate the stream even if stderr or the process status is lost.
    FileHandle.standardOutput.write(Data("# aborted\n".utf8))
    FileHandle.standardError.write(Data("Stopped: \(error)\n".utf8))
    exit(2)
}
