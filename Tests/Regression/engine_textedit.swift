// Run only with an explicitly authorized foreground TextEdit test. Operates
// exclusively on the matching empty test file in build/perf.
import AppKit
import ApplicationServices
import Carbon
import Foundation

enum Failure: Error { case verification(Int), focus, wrongDocument, source, events, timeout, setup }
let apple = "com.apple.inputmethod.SCIM.ITABC"
let keyboard = "org.lakphy.inputmethod.keyboard.Pinyin"
let trialPath = "build/perf/keyboard-engine.txt"
let file = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appendingPathComponent(trialPath).standardizedFileURL
let phrases = [("nihao","你好"),("kaixin","开心"),("jsj","计算机"),("pingguogs","苹果公司"),
               ("beijingdx","北京大学"),("zhongwenshuruf","中文输入法"),
               ("jintiantianqihenhao","今天天气很好"),("woxihuanchipingguo","我喜欢吃苹果")]
func timeNS() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
func ms(_ start: UInt64) -> Double { Double(timeNS() - start) / 1e6 }
func pause(_ duration: Int) { RunLoop.current.run(until: Date(timeIntervalSinceNow:Double(duration)/1000)) }
func attribute(_ obj: AXUIElement, _ key: String) -> CFTypeRef? {
    var result: CFTypeRef?
    guard AXUIElementCopyAttributeValue(obj,key as CFString,&result) == .success else { return nil }
    return result
}
func child(_ obj: AXUIElement, _ key: String) -> AXUIElement? {
    guard let value = attribute(obj,key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
}
func current() -> String {
    guard let item = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
          let prop = TISGetInputSourceProperty(item,kTISPropertyInputSourceID) else { return "" }
    return Unmanaged<CFString>.fromOpaque(prop).takeUnretainedValue() as String
}
func select(_ id: String) throws {
    let filter = [kTISPropertyInputSourceID as String:id] as CFDictionary
    guard let array = TISCreateInputSourceList(filter,false)?.takeRetainedValue(),
          CFArrayGetCount(array) > 0, let ref = CFArrayGetValueAtIndex(array,0),
          TISSelectInputSource(Unmanaged<TISInputSource>.fromOpaque(ref).takeUnretainedValue()) == noErr
          else { throw Failure.source }
    pause(690)
    guard current() == id else { throw Failure.source }
}
func isTest(_ w: AXUIElement) -> Bool {
    guard let url = attribute(w,"AXDocument") as? String, let path = URL(string:url), path.isFileURL else {return false}
    return path.standardizedFileURL.path == file.path
}

final class Trial {
    let te: NSRunningApplication
    let app: AXUIElement
    let window: AXUIElement
    let area: AXUIElement
    let oldApp: NSRunningApplication?
    let original: String
    let codes: [String:UInt16]
    var side = ""
    var round = 0
    var trial = ""
    var provider = ""
    private var clicks: UInt32 = 0
    init() throws {
        oldApp = NSWorkspace.shared.frontmostApplication
        original = current()
        guard !original.isEmpty, AXIsProcessTrusted(), CGPreflightPostEventAccess(),
              let target = NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.TextEdit").first
            else { throw Failure.setup }
        te = target
        let proc = AXUIElementCreateApplication(target.processIdentifier)
        app = proc
        guard let list = attribute(proc,"AXWindows") as? [AXUIElement],
              let w = list.first(where:isTest), let field = child(proc,"AXFocusedUIElement"),
              let owner = child(field,"AXWindow"), CFEqual(owner,w),
              attribute(field,"AXRole") as? String == "AXTextArea",
              attribute(field,"AXValue") as? String == ""
          else { throw Failure.wrongDocument }
        area = field
        window = w
        var keys: [String: UInt16] = ["space": 49, "esc": 53]
        for (c,k) in zip("asdfhgzxcvbqwertyuiopljknm",[0,1,2,3,4,5,6,7,8,9,11,12,13,14,15,17,16,32,34,31,35,37,38,40,45,46]) { keys[String(c)] = UInt16(k) }
        codes = keys
    }

    func checkFocus() throws {
        let system = AXUIElementCreateSystemWide()
        let foreground: Bool
        if let front = child(system,"AXFocusedApplication") {
            foreground = CFEqual(front, app)
        } else {
            // A dismissed system panel may leave AXFocusedApplication unavailable.
            // Require the system-wide focused element to be the exact test editor.
            foreground = te.isActive && child(system, "AXFocusedUIElement").map { CFEqual($0, area) } == true
        }
        guard foreground, let f = child(app,"AXFocusedUIElement"),
              CFEqual(f,area), let owner = child(f,"AXWindow"), CFEqual(owner,window),
              isTest(window) else { throw Failure.focus }
    }
    func text() throws -> String {
        // AX occasionally returns no value while NSTextView replaces marked
        // text. A missing reply never counts as the requested change.
        let start = timeNS()
        while true {
            var reply: CFTypeRef?
            let err = AXUIElementCopyAttributeValue(area,"AXValue" as CFString,&reply)
            if err == .success, let string = reply as? String { return string }
            guard ms(start) < 1000 && (err == .cannotComplete || err == .noValue || err == .failure) else {
                throw Failure.verification(#line)
            }
            usleep(600)
        }
    }
    func reset(_ expected: String) throws {
        try checkFocus()
        guard try text() == expected else { throw Failure.verification(#line) }
        guard current() == provider,
              CGEventSource.counterForEventType(.hidSystemState, eventType: .leftMouseDown) == clicks else { throw Failure.focus }
        if !expected.isEmpty {
            guard AXUIElementSetAttributeValue(area,"AXValue" as CFString,"" as CFString) == .success else { throw Failure.verification(#line) }
        }
        pause(55)
        guard try text().isEmpty else { throw Failure.verification(#line) }
    }
    @discardableResult func post(_ key: String, modifiers: CGEventFlags = []) throws -> UInt64 {
        guard let code = codes[key],
              let down = CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:true),
              let up = CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:false) else { throw Failure.events }
        down.flags = modifiers
        up.flags = down.flags
        try checkFocus()
        let switching = key == "space" && modifiers == .maskControl
        guard !provider.isEmpty, (current() == provider || switching),
              CGEventSource.counterForEventType(.hidSystemState, eventType: .leftMouseDown) == clicks else {
            throw Failure.focus
        }
        let start = timeNS()
        down.post(tap:.cghidEventTap)
        up.post(tap:.cghidEventTap)
        return start
    }
    func emit(_ metric: String, _ i: Int, _ elapsed: Double, _ ok: Bool = true) {
        print([String(round), side, trial, metric, String(i), String(format:"%.6f",elapsed), ok ? "ok" : "fail"].joined(separator:"\t"))
        fflush(stdout)
    }
    func waitFor(_ metric: String, _ i: Int, _ start: UInt64, _ predicate: () throws -> Bool) throws {
        while try !predicate() {
            if ms(start) > 1000 { emit(metric,i,ms(start),false); throw Failure.timeout }
            usleep(600)
        }
        let elapsed = ms(start)
        emit(metric,i,elapsed,elapsed < 1000)
        if elapsed >= 1000 { throw Failure.timeout }
    }
    // TIS may report the new input source while TextEdit still handles
    // Latin input. Require a live, cancellable composition before timing it.
    func warmup() throws {
        for _ in 0..<6 {
            try checkFocus()
            guard try text().isEmpty else { throw Failure.wrongDocument }
            if current() != provider {
                try post("space", modifiers: .maskControl)
                pause(460)
                continue
            }
            for c in "nihao" { try post(String(c)); pause(55) }
            pause(100)
            let marked = try text()
            guard marked.replacingOccurrences(of: " ", with: "").lowercased() == "nihao" else {
                throw Failure.verification(#line)
            }
            try post("esc")
            pause(125)
            let rest = try text()
            if rest.isEmpty { return }
            guard rest.lowercased() == "nihao" else { throw Failure.verification(#line) }
            try reset(rest)
            try post("space", modifiers: .maskControl)
            pause(460)
        }
        throw Failure.setup
    }
    func words(_ item: (String,String)) throws {
        trial = item.0
        guard try text().isEmpty else { throw Failure.wrongDocument }
        var prefix = ""
        for (index, c) in trial.enumerated() {
            let old = try text()
            prefix.append(c)
            let start = try post(String(c))
            try waitFor(index == 0 ? "first" : "next",index,start) { try text() != old }
            pause(15)
            guard try text().replacingOccurrences(of:" ",with:"") == prefix else { throw Failure.verification(#line) }
        }
        let end = try post("space")
        try waitFor("commit", trial.count, end) {
            let value = try text()
            return !value.isEmpty && value.unicodeScalars.allSatisfy { $0.properties.isIdeographic }
        }
        try checkFocus()
        let value = try text()
        guard !value.isEmpty, value.count <= trial.count,
              value.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }) else { throw Failure.verification(#line) }
        emit("top1", trial.count, 0, value == item.1)
        try reset(value)
    }
    func run(_ mode: String) throws {
        defer {
            if (try? checkFocus()) != nil {
                if current() != original { try? select(original) }
                if let previous = oldApp, previous != te, (try? checkFocus()) != nil {
                    _ = AXUIElementSetAttributeValue(AXUIElementCreateApplication(previous.processIdentifier),"AXFrontmost" as CFString,kCFBooleanTrue)
                }
            }
        }
        if !te.isActive {
            _ = AXUIElementPerformAction(window,kAXRaiseAction as CFString)
            _ = AXUIElementSetAttributeValue(app,"AXFrontmost" as CFString,kCFBooleanTrue)
            pause(480)
        }
        try checkFocus()
        clicks = CGEventSource.counterForEventType(.hidSystemState, eventType: .leftMouseDown)
        print("round\tside\tphrase\tmetric\tindex\tms\tstatus")
        let extras = [("bjdx","北京大学"),("shurufa","输入法"),("jisuanji","计算机"),("gzr","工作日"),
                      ("kj","科技"),("kf","开发"),("zhongguoren","中国人"),("xuexi","学习"),
                      ("gj","国家"),("gzh","公众号"),("xgbg","修改报告"),("shouji","手机"),
                      ("mingtian","明天"),("gzs","工作室"),("dyy","电影院"),("xiexie","谢谢")]
        for pass in 1...2 {
            let ordered = pass == 1 ? [apple, keyboard] : [keyboard, apple]
            for id in (mode == "paired" ? ordered : [keyboard]) {
                try checkFocus()
                guard try text().isEmpty else { throw Failure.wrongDocument }
                if current() != id { try select(id) }
                provider = id
                side = id == apple ? "apple" : mode == "old" ? "v9" : mode == "installed" ? "installed" : "v10"
                try warmup()
                round = 0
                try words(phrases[0])
                round = pass
                for item in phrases { try words(item) }
                if pass == 1 && mode != "old" {
                    round = 3
                    for item in extras { try words(item) }
                }
            }
        }
    }
}
do {
    guard let mode = CommandLine.arguments.dropFirst().first, ["paired","old","installed"].contains(mode) else {
        throw Failure.setup
    }
    try Trial().run(mode)
} catch {
    FileHandle.standardError.write(Data("Stopped: \(error)\n".utf8))
    exit(2)
}
